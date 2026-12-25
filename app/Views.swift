// 梅花转译 — 主窗口（重新设计的原生 macOS 布局 + 实时权限检测与申请）。
import AVFoundation
import AppKit
import SwiftUI

// MARK: - Live Permissions Monitor

@MainActor
final class PermissionState: ObservableObject {
    static let shared = PermissionState()

    @Published var accessibility = false
    @Published var microphone: AVAuthorizationStatus = .notDetermined
    @Published var note = ""
    @Published var resetting = false
    let isAdHoc = Inserter.isAdHocSigned

    private var timer: Timer?

    init() { refresh() }

    var allReady: Bool { accessibility && microphone == .authorized }

    var micLabel: String {
        switch microphone {
        case .authorized: return "已允许"
        case .notDetermined: return "待授权"
        case .denied: return "已拒绝"
        case .restricted: return "受限制"
        @unknown default: return "未知"
        }
    }

    func refresh() {
        accessibility = Inserter.trusted(ask: false)
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        if allReady {
            note = ""
            stopPolling()
        }
    }

    func startPolling() {
        refresh()
        guard !allReady, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in PermissionState.shared.refresh() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    /// Ask macOS to show the Accessibility dialog AND open System Settings so the user can toggle it immediately.
    func requestAccessibility() {
        note = ""
        let ok = Inserter.trusted(ask: true)
        accessibility = ok
        if !ok {
            Inserter.openAccessibilitySettings()
            if isAdHoc {
                note = "如果系统设置里「梅花转译」已是开启状态却仍显示待授权，通常是旧签名残留（临时签名每次编译都会变）。请点「重置旧记录」后重新允许；自行编译可先运行 ./deploy/signing-cert.sh。"
            } else {
                note = "如果系统设置里「梅花转译」已是开启状态却仍显示待授权，通常是旧版本签名残留。请点「重置旧记录」，再重新打开一次开关即可（后续用同一证书编译无需再开）。"
            }
        }
    }

    /// Request Microphone access directly when not determined, otherwise jump to System Settings → Microphone.
    func requestMicrophone() {
        note = ""
        let st = AVCaptureDevice.authorizationStatus(for: .audio)
        if st == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    let p = PermissionState.shared
                    p.refresh()
                    if !granted {
                        p.note = "麦克风被拒绝，请点「打开设置」手动允许。"
                    }
                }
            }
        } else if st == .denied || st == .restricted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        } else {
            refresh()
        }
    }

    /// Reveal the running .app bundle in Finder so the user can drag it into System Settings if needed.
    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Clear stale TCC entries for `local.plum.translate` (common after renaming 梅花翻译 → 梅花转译 or changing signature).
    func resetAccessibilityTCC() {
        guard !resetting else { return }
        resetting = true
        note = "正在清理旧的辅助功能记录…"
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", "Accessibility", "local.plum.translate"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
            } catch {
                await MainActor.run {
                    let s = PermissionState.shared
                    s.resetting = false
                    s.note = "无法调用 tccutil：\(error.localizedDescription)，请在系统设置中用「−」删除旧条目再重新添加。"
                }
                return
            }
            _ = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let code = p.terminationStatus
            try? await Task.sleep(nanoseconds: 400_000_000)
            await MainActor.run {
                let s = PermissionState.shared
                s.resetting = false
                s.refresh()
                if code == 0 {
                    s.note = "已清理旧的辅助功能记录，请在系统设置中重新打开「梅花转译」（若列表仍有旧项无效，先点「−」删除再拖入本应用）。"
                    _ = Inserter.trusted(ask: true)
                    Inserter.openAccessibilitySettings()
                } else {
                    s.note = "重置失败（退出码 \(code)），请在系统设置中先删掉旧条目再重新添加。"
                }
            }
        }
    }
}

// MARK: - Tabs

enum AppTab: String, CaseIterable, Identifiable {
    case dictation, live, text, proofread, models
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation: return "语音输入"
        case .live: return "实时语音"
        case .text: return "文字翻译"
        case .proofread: return "文档校对"
        case .models: return "本机模型"
        }
    }
    var subtitle: String {
        switch self {
        case .dictation: return "光标在哪，就说到哪"
        case .live: return "实时双语字幕"
        case .text: return "中英及多语互译"
        case .proofread: return "局域网模型校对"
        case .models: return "下载与状态管理"
        }
    }
    var lead: String {
        switch self {
        case .dictation: return "在任何能打字的地方开口就写 · 本机识别 · 不上传"
        case .live: return "会议、访谈、视频的声音 → 流式双语字幕"
        case .text: return "腾讯 Hy-MT3-7B · 支持中英互译与多种语言"
        case .proofread: return "仅连接本机或局域网 OpenAI 兼容服务 · 红删绿增"
        case .models: return "模型保存在 ~/models · 校验 SHA-256 后本地运行"
        }
    }
    var icon: String {
        switch self {
        case .dictation: return "mic.fill"
        case .live: return "waveform"
        case .text: return "character.bubble"
        case .proofread: return "checkmark.seal"
        case .models: return "shippingbox"
        }
    }
}

// MARK: - Root

@MainActor
struct ContentView: View {
    @ObservedObject var setup = ModelSetup.shared
    @ObservedObject var perms = PermissionState.shared
    @State private var skippedOnboarding = false
    @State private var tab: AppTab = .dictation

    var body: some View {
        Group {
            if setup.installed || skippedOnboarding {
                MainView(tab: $tab)
            } else {
                OnboardingView { skippedOnboarding = true }
            }
        }
        .onAppear { perms.startPolling() }
        .onDisappear { perms.stopPolling() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            perms.startPolling()
        }
    }
}

@MainActor
struct MainView: View {
    @Binding var tab: AppTab
    @ObservedObject var panel = DictationPanel.shared
    @State private var targetID = "auto"

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(tab: $tab)
            Rectangle().fill(PlumTheme.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(PlumTheme.line).frame(height: 1)
                Group {
                    switch tab {
                    case .dictation: DictationPane()
                    case .live: LivePane(targetID: targetID)
                    case .text: TextPane(targetID: targetID)
                    case .proofread: ProofreadPane()
                    case .models: ModelsPane()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            .background(PlumTheme.canvas)
        }
        .frame(minWidth: 1000, minHeight: 650)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.title).font(.system(size: 20, weight: .bold))
                Text(tab.lead).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if tab == .text || tab == .live {
                Picker("译为", selection: $targetID) {
                    Text("自动（中⇄英）").tag("auto")
                    Divider()
                    ForEach(languages) { Text($0.zh).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 170)
                .onChange(of: targetID) { Live.shared.setTarget($0) }
            }
            Button { DictationPanel.shared.toggle() } label: {
                Label(panel.isVisible ? "收起悬浮小条" : "悬浮小条", systemImage: "macwindow.on.rectangle")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help("总在最前面的语音输入小条（快捷键 ⌃⌥D）")
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background(PlumTheme.canvas)
    }
}

@MainActor
struct SidebarView: View {
    @Binding var tab: AppTab
    @ObservedObject var engine = Engine.shared
    @ObservedObject var speech = Speech.shared
    @ObservedObject var perms = PermissionState.shared

    var body: some View {
        ZStack {
            SidebarSurface()
            VStack(alignment: .leading, spacing: 0) {
                brand
                VStack(spacing: 4) {
                    ForEach(AppTab.allCases) { t in navRow(t) }
                }
                .padding(.horizontal, 12)
                Spacer(minLength: 12)
                statusCard
                privacy
            }
        }
        .frame(width: 228)
    }

    private var brand: some View {
        HStack(spacing: 11) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("梅花转译").font(.system(size: 16, weight: .bold))
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.5.1")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(plum)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(plum.opacity(0.14)))
                }
                Text("PLUM TRANSLATE")
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 18)
    }

    private func navRow(_ t: AppTab) -> some View {
        let active = tab == t
        let needsPerm = t == .dictation && !perms.allReady
        return Button { tab = t } label: {
            HStack(spacing: 10) {
                Image(systemName: t.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(active ? plum : Color.primary.opacity(0.06))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title)
                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.85))
                    Text(t.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                if needsPerm {
                    StatusDot(color: .orange, size: 7)
                } else if t == .dictation {
                    Text("⌃⌥D")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? plum.opacity(0.11) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? plum.opacity(0.24) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            statusRow(dot: speech.ready ? .green : .secondary.opacity(0.45),
                      title: "语音识别", value: speech.ready ? speech.label : "按需加载")
            statusRow(dot: engineStatusColor, title: "翻译模型", value: engineStatusText)
            Divider().opacity(0.6)
            Button { tab = .dictation } label: {
                statusRow(dot: perms.allReady ? .green : .orange,
                          title: "系统权限", value: perms.allReady ? "已就绪" : "待授权")
            }
            .buttonStyle(.plain)
            if case .failed = engine.state {
                Button(engine.lowMemory ? "内存不够 · 重试" : "加载失败 · 重试") { engine.start() }
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(PlumTheme.line, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func statusRow(dot: Color, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            StatusDot(color: dot, size: 6)
            Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
        }
    }

    private var engineStatusColor: Color {
        switch engine.state {
        case .ready: return .green
        case .starting: return .orange
        case .failed: return .red
        case .idle: return .secondary.opacity(0.45)
        }
    }

    private var engineStatusText: String {
        switch engine.state {
        case .ready: return engine.label
        case .starting: return "加载中…"
        case .failed: return engine.lowMemory ? "内存不够" : "未加载"
        case .idle: return "按需加载"
        }
    }

    private var privacy: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 9))
            Text("音频与译文仅在本机处理").font(.system(size: 10))
        }
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

// MARK: - 语音输入（默认首页）

@MainActor
struct DictationPane: View {
    @ObservedObject var d = Dictation.shared
    @ObservedObject var panel = DictationPanel.shared
    @ObservedObject var perms = PermissionState.shared
    @AppStorage("asrEngine") private var asr = ASRChoice.auto.rawValue
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hero
                if !perms.allReady { permissionsCard }
                settingsCard
                recentCard
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
        }
        .onAppear { perms.refresh() }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 20) {
            Button { d.toggle() } label: {
                ZStack {
                    Circle()
                        .stroke(plum.opacity(d.running ? 0.38 : 0.16), lineWidth: 2)
                        .frame(width: 74 + CGFloat(d.level) * 16, height: 74 + CGFloat(d.level) * 16)
                    Circle()
                        .fill(d.running
                              ? LinearGradient(colors: [plum, plum.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                              : LinearGradient(colors: [plum.opacity(0.16), plum.opacity(0.10)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 64, height: 64)
                    Circle()
                        .strokeBorder(plum.opacity(d.running ? 0.5 : 0.25), lineWidth: 1)
                        .frame(width: 64, height: 64)
                    Image(systemName: d.running ? "stop.fill" : "mic.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(d.running ? Color.white : plum)
                }
                .frame(width: 92, height: 92)
                .animation(.easeOut(duration: 0.10), value: d.level)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(d.running ? "停止语音输入" : "开始语音输入")

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(d.running ? "正在听你说话…" : "开口就写")
                        .font(.system(size: 21, weight: .bold))
                    if d.running {
                        StatusPill(text: d.targetApp.isEmpty ? "等待焦点" : "→ \(d.targetApp)", color: .green)
                    } else {
                        StatusPill(text: "跨应用输入", color: plum, icon: "scope")
                    }
                }
                Text(d.running
                     ? "说完一句稍停一下，文字会直接落在光标处。"
                     : (panel.isVisible
                        ? "悬浮小条已在右上角：切到目标应用点一下输入框，再点小条麦克风即可直接说话。"
                        : "把光标放进 Pages、Word、浏览器或聊天框，按 ⌃⌥D 或点开始说话，文字直接输入到光标处。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(d.status)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            Spacer(minLength: 10)

            VStack(alignment: .trailing, spacing: 8) {
                Button { d.toggle() } label: {
                    Label(d.running ? "停止输入" : "开始说话", systemImage: d.running ? "stop.fill" : "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(minWidth: 112)
                }
                .buttonStyle(.borderedProminent)
                .tint(plum)
                .controlSize(.large)

                HStack(spacing: 8) {
                    Button { panel.toggle() } label: {
                        Text(panel.isVisible ? "收起悬浮小条" : "悬浮小条")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    HStack(spacing: 4) {
                        KeyCap(text: "⌃⌥D")
                        Text("全局开关").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(20)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PlumTheme.card)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(
                    LinearGradient(colors: [plum.opacity(0.09), plum.opacity(0.02), Color.clear],
                                   startPoint: .topLeading, endPoint: .trailing)
                )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(plum.opacity(0.18), lineWidth: 1)
        )
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("系统权限（首次使用需要允许）", systemImage: "hand.raised.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("重新检查") { perms.refresh() }
                    .controlSize(.small)
            }

            Divider().opacity(0.6)

            permissionRow(
                icon: "accessibility",
                title: "辅助功能",
                detail: "把识别到的文字粘贴进其他 App，并执行换行、撤销等语音命令。",
                ok: perms.accessibility,
                label: perms.accessibility ? "已允许" : "待授权"
            ) {
                Button("请求并打开设置") { perms.requestAccessibility() }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                Button("在访达中显示") { perms.revealAppInFinder() }
                    .controlSize(.small)
                    .help("如果系统设置里没有自动出现，可将梅花转译.app 拖入列表")
                Button(perms.resetting ? "重置中…" : "重置旧记录") { perms.resetAccessibilityTCC() }
                    .controlSize(.small)
                    .disabled(perms.resetting)
                    .help("改名或更换签名导致开关已开但仍失效时，清除旧记录后重新请求")
            }

            Divider().opacity(0.45)

            permissionRow(
                icon: "mic.fill",
                title: "麦克风",
                detail: "只在本机采集音频做识别，不会上传到任何服务器。",
                ok: perms.microphone == .authorized,
                label: perms.micLabel
            ) {
                Button(perms.microphone == .notDetermined ? "允许麦克风" : "打开设置") { perms.requestMicrophone() }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
            }

            if !perms.note.isEmpty {
                Text(perms.note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .plumCard(padding: 14, radius: 14, tint: Color.orange.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private func permissionRow<Actions: View>(
        icon: String, title: String, detail: String, ok: Bool, label: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ok ? Color.green : Color.orange)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill((ok ? Color.green : Color.orange).opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    StatusPill(text: label, color: ok ? .green : .orange)
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !ok {
                HStack(spacing: 6) { actions() }
            }
        }
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("偏好设置").font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("修改自动保存").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    settingField("说的语言") {
                        Picker("", selection: $d.language) {
                            Text("自动识别").tag("auto")
                            Text("中文").tag("zh")
                            Text("英文").tag("en")
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                    settingField("输出内容") {
                        Picker("", selection: $d.output) {
                            ForEach(Dictation.Output.allCases) { Text($0.rawValue).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                }
                GridRow {
                    settingField("停顿多久算一句") {
                        Picker("", selection: Binding(get: { d.endSilence }, set: { d.setPause($0) })) {
                            ForEach(pauseSteps, id: \.self) { s in
                                Text(String(format: "%.2g 秒", s) + (s == 0.45 ? "（推荐）" : "")).tag(s)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                    settingField("语音识别引擎") {
                        Picker("", selection: $asr) {
                            ForEach(ASRChoice.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Toggle("中文自动转简体", isOn: $d.simplified)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))
                Spacer()
                HStack(spacing: 6) {
                    Text("语音命令").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    CommandChip(phrase: "换行", key: "⇧↩")
                    CommandChip(phrase: "另起一段", key: "↩")
                    CommandChip(phrase: "撤销", key: "⌘Z")
                }
            }
        }
        .plumCard(padding: 18, radius: 14)
    }

    private func settingField<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近记录").font(.system(size: 13.5, weight: .semibold))
                Text("即使目标窗口失焦也会保留在这里").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                if !d.recent.isEmpty {
                    Button(copied ? "已复制" : "复制全部") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(d.recent.joined(separator: "\n"), forType: .string)
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    }
                    .controlSize(.small)
                    Button("清空") { d.recent.removeAll() }
                        .controlSize(.small)
                }
            }
            if d.recent.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble").foregroundStyle(.tertiary)
                    Text("尚未开始语音输入。按 ⌃⌥D 或点上方「开始说话」，说过的句子会出现在这里。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(d.recent.suffix(8).enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.hasPrefix("⏎") ? "return" : "quote.opening")
                                .font(.system(size: 9.5))
                                .foregroundStyle(plum.opacity(0.75))
                                .padding(.top, 3)
                            Text(item).font(.system(size: 12.5)).textSelection(.enabled)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PlumTheme.well))
                    }
                }
            }
        }
        .plumCard(padding: 18, radius: 14)
    }
}

// MARK: - 文字翻译

@MainActor
struct TextPane: View {
    @ObservedObject var engine = Engine.shared
    let targetID: String
    @State private var source = ""
    @State private var output = ""
    @State private var job: Task<Void, Never>?
    @State private var info = ""
    @State private var copied = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                editorCard(title: "原文", count: source.count, text: $source, editable: true) {
                    Button("粘贴") { source = NSPasteboard.general.string(forType: .string) ?? source }
                        .controlSize(.small)
                    Button("清空") { source = ""; output = ""; info = "" }
                        .controlSize(.small)
                        .disabled(source.isEmpty && output.isEmpty)
                }
                editorCard(title: "译文 · \(resolveTarget(targetID, for: source).zh)",
                           count: output.count, text: $output, editable: false) {
                    Button(copied ? "已复制" : "复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(output, forType: .string)
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    }
                    .controlSize(.small)
                    .disabled(output.isEmpty)
                }
            }
            HStack(spacing: 10) {
                Text(info.isEmpty ? "支持中英互译及日、韩、法、德、西、俄语" : info)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if job != nil {
                    Button("停止") { job?.cancel(); job = nil }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("翻译  ⌘↩") { translate() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .tint(plum)
                        .controlSize(.large)
                        .disabled(engine.state == .starting || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func editorCard<B: View>(
        title: String, count: Int, text: Binding<String>, editable: Bool,
        @ViewBuilder buttons: () -> B
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                if count > 0 {
                    Text("\(count) 字")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                buttons()
            }
            if editable {
                TextEditor(text: text)
                    .font(.system(size: 14.5))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .plumWell(padding: 10, radius: 10)
            } else {
                ScrollView {
                    Text(text.wrappedValue.isEmpty ? "译文会流式显示在这里…" : text.wrappedValue)
                        .font(.system(size: 14.5))
                        .lineSpacing(4)
                        .foregroundStyle(text.wrappedValue.isEmpty ? .tertiary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .plumWell(padding: 12, radius: 10)
            }
        }
        .plumCard(padding: 14, radius: 14)
    }

    private func translate() {
        let text = source
        let target = resolveTarget(targetID, for: text)
        output = ""
        info = "准备翻译…"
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
                info = String(format: "完成 · 用时 %.1f 秒", Date().timeIntervalSince(started))
            } catch {
                info = Task.isCancelled ? "已停止" : "出错：\(error.localizedDescription)"
            }
            job = nil
        }
    }
}

// MARK: - 实时语音

let pauseSteps: [Double] = [0.25, 0.3, 0.35, 0.45, 0.6, 0.8, 1.0, 1.5]

@MainActor
struct LivePane: View {
    @ObservedObject var live = Live.shared
    @ObservedObject var engine = Engine.shared
    let targetID: String
    @State private var device = -1
    @State private var spoken = "auto"
    @AppStorage("endSilence") private var endSilence = 0.45
    @State private var note = ""

    var body: some View {
        VStack(spacing: 12) {
            controls
            transcript
            footer
        }
        .onAppear {
            live.setTarget(targetID)
            live.loadDevices()
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            compactPicker("输入设备") {
                Picker("输入", selection: $device) {
                    Text("系统默认输入").tag(-1)
                    ForEach(live.devices, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .disabled(live.running)
            }
            compactPicker("说的语言", maxWidth: 150) {
                Picker("说的语言", selection: $spoken) {
                    ForEach(spokenLanguages, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .disabled(live.running)
            }
            compactPicker("停顿断句", maxWidth: 180) {
                Picker("停顿多久算一句", selection: $endSilence) {
                    ForEach(pauseSteps, id: \.self) { s in
                        Text(String(format: "%.2g 秒", s) + (s == 0.45 ? "（推荐）" : "")).tag(s)
                    }
                }
                .labelsHidden()
                .onChange(of: endSilence) { live.setSensitivity($0) }
            }
            if live.running {
                Button { live.stop() } label: {
                    Label("停止", systemImage: "stop.fill").frame(minWidth: 84)
                }
                .buttonStyle(.borderedProminent)
                .tint(.gray)
                .controlSize(.large)
                .padding(.top, 14)
            } else {
                Button { live.start(device: device, spoken: spoken, target: targetID, endSilence: endSilence) } label: {
                    Label("开始监听", systemImage: "mic.fill").frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(plum)
                .controlSize(.large)
                .padding(.top, 14)
            }
        }
        .plumCard(padding: 14, radius: 14)
    }

    private func compactPicker<C: View>(_ title: String, maxWidth: CGFloat = .infinity, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            content().frame(maxWidth: maxWidth)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if live.entries.isEmpty { emptyTranscript }
                    ForEach(live.entries) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            if e.partial {
                                Text(e.source.isEmpty ? "正在听…" : e.source)
                                    .font(.system(size: 13.5)).italic().foregroundStyle(.tertiary)
                            } else {
                                Text(e.source).font(.system(size: 13.5)).foregroundStyle(.secondary)
                                Text(e.translation.isEmpty ? "…" : e.translation)
                                    .font(.system(size: 17, weight: .medium))
                                if !e.timing.isEmpty {
                                    Text(e.timing).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PlumTheme.well))
                        .textSelection(.enabled)
                        .id(e.id)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .plumCard(padding: 0, radius: 14)
            .onChange(of: (live.entries.last?.translation ?? "") + (live.entries.last?.source ?? "")) { _ in
                if let last = live.entries.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private var emptyTranscript: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(plum)
                .frame(width: 60, height: 60)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(plum.opacity(0.12)))
            Text("把会议、访谈、视频的声音，变成实时双语字幕")
                .font(.system(size: 16, weight: .semibold))
            Text("选好输入设备，点「开始监听」，说完一句稍停一下即可。\n若没有内置麦克风，可连接外接话筒或虚拟声卡。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if live.running { StatusDot(color: .red, size: 7) }
            Text(note.isEmpty ? live.status : note)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("复制全部") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(live.transcript, forType: .string)
            }
            .controlSize(.small)
            .disabled(live.entries.isEmpty)
            Button("保存记录") {
                if let p = live.save() { note = "已保存：\(p)" }
            }
            .controlSize(.small)
            .disabled(live.entries.isEmpty)
            Button("清空") { live.entries.removeAll(); note = "" }
                .controlSize(.small)
                .disabled(live.entries.isEmpty)
        }
    }
}

// MARK: - 本机模型

@MainActor
struct ModelDownloadBar: View {
    @ObservedObject var setup = ModelSetup.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(setup.statusLine)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text("\(Int(setup.progress * 100))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(plum)
            }
            ProgressView(value: setup.progress).tint(plum)
            HStack {
                Text("下载完成后自动核对 SHA-256，校验通过才放入 ~/models。")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { setup.cancel() }.controlSize(.small)
            }
        }
        .plumCard(padding: 14)
    }
}

@MainActor
struct ModelsPane: View {
    @ObservedObject var setup = ModelSetup.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary
                engineRow
                VStack(spacing: 0) {
                    modelRow(icon: "waveform.badge.mic", title: "Qwen3-ASR-1.7B", subtitle: "语音识别 · 默认",
                             size: "2.3 GB", ready: Config.asrInstalled,
                             note: "中文更准，运行时约 3 GB 内存。")
                    Divider().opacity(0.6)
                    modelRow(icon: "waveform", title: "Whisper large-v3-turbo", subtitle: "语音识别 · 备用",
                             size: "547 MB", ready: FileManager.default.fileExists(atPath: Config.whisperModel),
                             note: "内存紧张或手动选择时使用。")
                    Divider().opacity(0.6)
                    modelRow(icon: "character.book.closed", title: "Hy-MT3-7B", subtitle: "翻译模型",
                             size: "4.8 / 8.1 GB", ready: setup.translationReady,
                             note: translationNote)
                }
                .plumCard(padding: 16)
                controls
                if setup.active { ModelDownloadBar() }
                if let f = setup.failed {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(f).font(.system(size: 11.5)).textSelection(.enabled)
                        Spacer()
                        Button("重试") { setup.failed = nil; setup.start() }.controlSize(.small)
                    }
                    .plumCard(padding: 12)
                }
                packaging
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
        }
        .onAppear { setup.refresh() }
    }

    private var translationNote: String {
        if let m = Config.models.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            return "已安装 Hy-MT3-7B \(m.label)，首次翻译时按需加载。"
        }
        return "尚未安装，可选 Q4_K_M（4.8 GB）或 Q8_0（8.1 GB）。"
    }

    private var summary: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("模型目录：~/models").font(.system(size: 13.5, weight: .semibold))
                Text("仅监听 127.0.0.1，全在本机运行；当前可用内存约 \(String(format: "%.1f", availableMemoryGB())) GB。")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("打开文件夹") {
                NSWorkspace.shared.open(URL(fileURLWithPath: Config.home + "/models"))
            }
            .controlSize(.small)
        }
        .plumCard(padding: 16)
    }

    private var engineRow: some View {
        HStack(spacing: 12) {
            Image(systemName: setup.depsReady ? "cpu.fill" : "wrench.and.screwdriver")
                .font(.system(size: 13))
                .foregroundStyle(setup.depsReady ? .green : .orange)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill((setup.depsReady ? Color.green : Color.orange).opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text("运行引擎 · llama.cpp & whisper.cpp").font(.system(size: 13, weight: .semibold))
                Text(setup.depsLine.isEmpty
                     ? (setup.depsReady ? "llama-server 与 whisper-server 均已就绪。" : "需要先通过 Homebrew 安装 llama.cpp（≥ 1.2.0）与 whisper.cpp。")
                     : setup.depsLine)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if setup.depsReady {
                StatusPill(text: "已就绪", color: .green, icon: "checkmark.circle.fill")
            } else if setup.brewAvailable {
                Button(setup.depsInstalling ? "安装中…" : "一键安装") { setup.installDependencies() }
                    .controlSize(.small)
                    .disabled(setup.depsInstalling)
            } else {
                StatusPill(text: "未安装", color: .orange)
            }
        }
        .plumCard(padding: 14)
    }

    private func modelRow(icon: String, title: String, subtitle: String, size: String,
                          ready: Bool, note: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(plum)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(plum.opacity(0.11)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(size)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            StatusPill(text: ready ? "已就绪" : "待下载",
                       color: ready ? .green : .secondary,
                       icon: ready ? "checkmark.circle.fill" : "arrow.down.circle")
        }
        .padding(.vertical, 10)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("重新检查") { setup.refresh() }.controlSize(.regular)
            if !setup.missingAssets.isEmpty {
                Button("下载缺失模型 · \(setup.missingSizeText)") { setup.start() }
                    .buttonStyle(.borderedProminent)
                    .tint(plum)
            }
            Spacer()
        }
    }

    private var packaging: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: "COMMAND LINE")
            Text("终端部署与打包").font(.system(size: 13, weight: .semibold))
            Text("./deploy/setup.sh q4   # 安装引擎、校验模型并编译 App")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("./deploy/make-pkg.sh   # 生成轻量 .pkg 安装包（首次启动自动下载模型）")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .plumCard(padding: 15)
    }
}

// MARK: - 首次启动：准备本地模型

@MainActor
struct OnboardingView: View {
    @ObservedObject var setup = ModelSetup.shared
    let onSkip: () -> Void

    var body: some View {
        ZStack {
            PlumTheme.canvas
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(alignment: .leading, spacing: 6) {
                        Text("准备本地模型")
                            .font(.system(size: 26, weight: .bold))
                        Text("安装包只包含 App 本体；模型将下载到 ~/models 并逐个核对 SHA-256。完成后语音与文字全程离线可用。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    engineCard
                    assetList
                    if setup.active {
                        ModelDownloadBar()
                    } else if let f = setup.failed {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(f).font(.system(size: 11.5)).textSelection(.enabled)
                            Spacer()
                            Button("重试") { setup.failed = nil; setup.start() }.controlSize(.small)
                        }
                        .plumCard(padding: 12)
                    } else {
                        startRow
                    }
                    Text("下载源：hf-mirror.com，失败时自动切换 huggingface.co。")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                .padding(32)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 1000, minHeight: 650)
        .onAppear {
            setup.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("梅花转译").font(.system(size: 18, weight: .bold))
                Text("首次启动 · 本机环境检查").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("先进入主界面") { onSkip() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private var engineCard: some View {
        HStack(spacing: 12) {
            Image(systemName: setup.depsReady ? "checkmark.circle.fill" : "wrench.and.screwdriver")
                .foregroundStyle(setup.depsReady ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(setup.depsReady ? "运行引擎已就绪" : "需要安装运行引擎")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(setup.depsReady
                     ? "已检测到 llama-server 与 whisper-server。"
                     : (setup.brewAvailable
                        ? "点击右侧按钮通过 Homebrew 安装 llama.cpp 与 whisper.cpp。"
                        : "请先安装 Homebrew，再运行 brew install llama.cpp whisper.cpp。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if !setup.depsReady, setup.brewAvailable {
                Button(setup.depsInstalling ? "安装中…" : "用 Homebrew 安装") { setup.installDependencies() }
                    .controlSize(.small)
                    .disabled(setup.depsInstalling)
            }
        }
        .plumCard(padding: 14)
    }

    private var assetList: some View {
        VStack(spacing: 0) {
            ForEach(Array(setup.displayAssets.enumerated()), id: \.element.id) { index, a in
                HStack(spacing: 12) {
                    Image(systemName: setup.exists(a) ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(setup.exists(a) ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title).font(.system(size: 13, weight: .semibold))
                        Text(a.note).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(a.sizeText).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    StatusPill(text: setup.exists(a) ? "已就绪" : "待下载", color: setup.exists(a) ? .green : .secondary)
                }
                .padding(.vertical, 10)
                if index < setup.displayAssets.count - 1 { Divider().opacity(0.6) }
            }
        }
        .plumCard(padding: 16)
    }

    private var startRow: some View {
        HStack(spacing: 12) {
            if !setup.translationReady {
                Picker("翻译模型", selection: Binding(get: { setup.quant }, set: { setup.setQuant($0) })) {
                    Text("Q4_K_M · 4.8 GB（推荐 16 GB）").tag("q4")
                    Text("Q8_0 · 8.1 GB（更准）").tag("q8")
                }
                .labelsHidden()
                .frame(width: 240)
            }
            if setup.missingBytes == 0 {
                Button { onSkip() } label: {
                    Label("进入主界面", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(plum).controlSize(.large)
            } else {
                Button { setup.start() } label: {
                    Label("下载缺失模型 · \(setup.missingSizeText)", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(plum).controlSize(.large)
            }
            Spacer()
        }
    }
}
