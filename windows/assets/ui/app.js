(() => {
  const qs = new URLSearchParams(location.search);
  const TOKEN = qs.get("token") || "";
  const IS_PILL = qs.get("mode") === "pill";
  const TABS = [
    { id: "dictation", title: "语音输入", sub: "光标在哪，就说到哪", lead: "在任何能打字的地方开口就写 · 本机识别 · 不上传", icon: "🎙" },
    { id: "live", title: "实时语音", sub: "实时双语字幕", lead: "会议、访谈、视频的声音 → 流式双语字幕", icon: "〰" },
    { id: "text", title: "文字翻译", sub: "中英及多语互译", lead: "腾讯 Hy-MT3-7B · 支持中英互译与多种语言", icon: "译" },
    { id: "proofread", title: "文档校对", sub: "局域网模型校对", lead: "仅连接本机或局域网 OpenAI 兼容服务 · 红删绿增", icon: "✓" },
    { id: "models", title: "本机模型", sub: "下载与状态管理", lead: "支持自定义模型目录、SHA-256 校验与断点续传", icon: "⬡" },
  ];

  let curTab = "dictation";
  let lastState = null;
  let lastProofResult = "";
  let lastProofDiff = [];
  let initedForm = false;

  const $ = (id) => document.getElementById(id);
  const headers = () => ({ "Content-Type": "application/json", "X-Plum-Token": TOKEN });
  async function api(path, opts = {}) {
    const res = await fetch(path, { ...opts, headers: { ...(opts.headers || {}), "X-Plum-Token": TOKEN } });
    return res.json();
  }
  function esc(s) {
    return (s || "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  if (IS_PILL) {
    $("pill-root").classList.remove("hidden");
    $("pill-mic").onclick = () => api("/api/dict/toggle", { method: "POST" }).then(poll);
    $("pill-open").onclick = () => window.open(`/?token=${encodeURIComponent(TOKEN)}`, "_blank");
  } else {
    $("app-root").classList.remove("hidden");
    renderNav();
    switchTab("dictation");
    wireEvents();
  }

  function renderNav() {
    const nav = $("nav");
    nav.innerHTML = TABS.map((t) => `
      <button class="nav-item ${t.id === curTab ? "active" : ""}" data-tab="${t.id}">
        <span class="nav-ico">${t.icon}</span>
        <span>
          <div class="nav-title">${t.title}</div>
          <div class="nav-sub">${t.sub}</div>
        </span>
      </button>`).join("");
    nav.querySelectorAll(".nav-item").forEach((el) => {
      el.onclick = () => switchTab(el.dataset.tab);
    });
  }

  function switchTab(id) {
    curTab = id;
    const t = TABS.find((x) => x.id === id) || TABS[0];
    $("page-title").textContent = t.title;
    $("page-lead").textContent = t.lead;
    $("global-target").classList.toggle("hidden", !(id === "text" || id === "live"));
    TABS.forEach((x) => $("pane-" + x.id).classList.toggle("hidden", x.id !== id));
    renderNav();
  }

  function saveCurrentSettings() {
    const payload = {
      modelsDir: $("mod-dir").value.trim(),
      modelQuant: $("mod-quant").value,
      asrEngine: $("set-asr").value,
      dictLanguage: $("set-lang").value,
      dictOutput: $("set-output").value,
      dictSimplified: $("set-simp").checked,
      dictDevice: parseInt($("live-device").value || "-1", 10),
      endSilence: parseFloat($("set-silence").value || "0.45"),
      proofURL: $("pr-url").value.trim(),
      proofModel: $("pr-model").value,
    };
    return fetch("/api/settings", { method: "POST", headers: headers(), body: JSON.stringify(payload) });
  }

  function wireEvents() {
    $("btn-open-pill").onclick = () => api("/api/pill/open", { method: "POST" });
    $("dict-mic-btn").onclick = () => api("/api/dict/toggle", { method: "POST" }).then(poll);
    $("dict-toggle-btn").onclick = () => api("/api/dict/toggle", { method: "POST" }).then(poll);
    $("dict-copy-btn").onclick = () => {
      const text = ((lastState && lastState.dict.recent) || []).join("\n");
      if (text) navigator.clipboard.writeText(text);
    };
    $("dict-clear-btn").onclick = () => api("/api/dict/clear", { method: "POST" }).then(poll);

    ["set-lang", "set-output", "set-silence", "set-asr", "set-simp", "mod-quant"].forEach((id) => {
      $(id).onchange = () => saveCurrentSettings().then(poll);
    });

    $("live-toggle-btn").onclick = () => {
      if (lastState && lastState.live.running) {
        api("/api/live/stop", { method: "POST" }).then(poll);
      } else {
        fetch("/api/live/start", {
          method: "POST", headers: headers(),
          body: JSON.stringify({
            device: parseInt($("live-device").value || "-1", 10),
            spoken: $("live-lang").value || "auto",
            target: $("global-target").value || "auto",
            endSilence: parseFloat($("live-silence").value || "0.45"),
          }),
        }).then(poll);
      }
    };
    $("live-copy-btn").onclick = () => {
      const lines = ((lastState && lastState.live.entries) || []).map((e) => `[${e.time}] ${e.source}\n${e.translation}`);
      if (lines.length) navigator.clipboard.writeText(lines.join("\n\n"));
    };
    $("live-save-btn").onclick = async () => {
      const r = await api("/api/live/save", { method: "POST" });
      $("live-status").textContent = r.ok ? "已保存：" + r.path : (r.error || "保存失败");
    };
    $("live-clear-btn").onclick = () => api("/api/live/clear", { method: "POST" }).then(poll);

    $("tr-src").oninput = () => {
      const n = $("tr-src").value.length;
      $("tr-src-count").textContent = n > 0 ? `${n} 字` : "";
    };
    $("tr-src").onkeydown = (e) => {
      if (e.ctrlKey && e.key === "Enter") { e.preventDefault(); runTranslate(); }
    };
    $("tr-paste-btn").onclick = async () => {
      try { $("tr-src").value = await navigator.clipboard.readText(); $("tr-src").oninput(); } catch (_) {}
    };
    $("tr-clear-btn").onclick = () => {
      $("tr-src").value = ""; $("tr-src-count").textContent = "";
      $("tr-out").textContent = "译文会流式显示在这里…"; $("tr-out").classList.add("placeholder");
      $("tr-info").textContent = "支持中英互译及日、韩、法、德、西、俄语";
    };
    $("tr-copy-btn").onclick = () => {
      if (!$("tr-out").classList.contains("placeholder")) navigator.clipboard.writeText($("tr-out").textContent);
    };
    $("tr-run-btn").onclick = runTranslate;

    $("pr-check-btn").onclick = async () => {
      $("pr-badge").textContent = "连接中…";
      const r = await api("/api/proof/check", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ url: $("pr-url").value.trim(), token: $("pr-token").value }),
      });
      $("pr-token").value = "";
      if (r.ok) {
        $("pr-badge").textContent = "已连接";
        $("pr-badge").className = "pill-badge ok";
        $("pr-msg").textContent = r.message;
        $("pr-model").innerHTML = (r.models || []).map((m) => `<option value="${esc(m)}">${esc(m)}</option>`).join("") || `<option value="">默认模型</option>`;
      } else {
        $("pr-badge").textContent = "未连接";
        $("pr-badge").className = "pill-badge warn";
        $("pr-msg").textContent = r.message || "连接失败";
      }
    };
    $("pr-file").onchange = async (e) => {
      const f = e.target.files[0];
      if (!f) return;
      const fd = new FormData(); fd.append("file", f);
      const res = await fetch("/api/proof/import-docx", { method: "POST", headers: { "X-Plum-Token": TOKEN }, body: fd });
      const data = await res.json();
      if (data.ok) {
        $("pr-src").value = data.text;
        $("pr-file-title").textContent = "原文 · " + data.name;
      } else {
        $("pr-info").textContent = "读取文件失败：" + data.error;
      }
    };
    $("pr-clear-btn").onclick = () => {
      $("pr-src").value = ""; $("pr-file-title").textContent = "原文";
      lastProofResult = ""; lastProofDiff = [];
      $("pr-out").textContent = "校对后的文本会显示在这里，红色删除、绿色新增…";
      $("pr-out").classList.add("placeholder");
    };
    $("pr-show-diff").onchange = renderProofOutput;
    $("pr-copy-btn").onclick = () => { if (lastProofResult) navigator.clipboard.writeText(lastProofResult); };
    $("pr-docx-btn").onclick = async () => {
      if (!lastProofResult) return;
      const res = await fetch("/api/proof/export-docx", { method: "POST", headers: headers(), body: JSON.stringify({ text: lastProofResult }) });
      const blob = await res.blob();
      const a = document.createElement("a");
      a.href = URL.createObjectURL(blob); a.download = "校对结果.docx"; a.click();
    };
    $("pr-run-btn").onclick = async () => {
      const text = $("pr-src").value;
      if (!text.trim()) return;
      $("pr-info").textContent = "校对中…";
      const r = await api("/api/proof/run", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ url: $("pr-url").value.trim(), model: $("pr-model").value, text }),
      });
      if (!r.ok) { $("pr-info").textContent = "校对失败：" + (r.error || ""); return; }
      lastProofResult = r.result; lastProofDiff = r.diff || [];
      renderProofOutput();
      $("pr-info").textContent = `完成：改了 ${r.changes || 0} 处（红色删除，绿色新增）`;
    };

    $("mod-save-dir").onclick = () => saveCurrentSettings().then(poll);
    $("mod-refresh-btn").onclick = poll;
    $("mod-dl-btn").onclick = () => api("/api/models/download", { method: "POST" }).then(poll);
    $("mod-cancel-btn").onclick = () => api("/api/models/cancel", { method: "POST" }).then(poll);
    $("eng-install-btn").onclick = () => {
      fetch("/api/engines/install", { method: "POST", headers: headers(), body: JSON.stringify({ backend: $("eng-backend").value }) }).then(poll);
    };
  }

  function renderProofOutput() {
    const out = $("pr-out");
    if (!lastProofResult) return;
    out.classList.remove("placeholder");
    if ($("pr-show-diff").checked && lastProofDiff.length) {
      out.innerHTML = lastProofDiff.map((sp) => {
        const cls = sp.kind === "del" ? "diff-del" : sp.kind === "ins" ? "diff-ins" : "";
        return cls ? `<span class="${cls}">${esc(sp.text)}</span>` : esc(sp.text);
      }).join("");
    } else {
      out.textContent = lastProofResult;
    }
  }

  async function runTranslate() {
    const text = $("tr-src").value;
    if (!text.trim()) return;
    const out = $("tr-out");
    out.textContent = ""; out.classList.remove("placeholder");
    $("tr-run-btn").disabled = true;
    const t0 = performance.now();
    try {
      const res = await fetch("/api/translate", {
        method: "POST", headers: headers(),
        body: JSON.stringify({ text, target: $("global-target").value || "auto" }),
      });
      const reader = res.body.getReader();
      const dec = new TextDecoder();
      let buf = "";
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const parts = buf.split("\n\n");
        buf = parts.pop();
        for (const p of parts) {
          if (!p.startsWith("data: ")) continue;
          const ev = JSON.parse(p.slice(6));
          if (ev.type === "status") $("tr-info").textContent = ev.data;
          if (ev.type === "chunk") out.textContent += ev.data;
          if (ev.type === "error") $("tr-info").textContent = "出错：" + ev.data;
          if (ev.type === "done") {
            $("tr-out-title").textContent = "译文 · " + ev.data;
            $("tr-info").textContent = `完成 · 用时 ${((performance.now() - t0) / 1000).toFixed(1)} 秒`;
          }
        }
      }
    } catch (e) {
      $("tr-info").textContent = "出错：" + e.message;
    } finally {
      $("tr-run-btn").disabled = false;
    }
  }

  function applyState(st) {
    lastState = st;
    if (IS_PILL) {
      $("pill-mic").classList.toggle("running", st.dict.running);
      $("pill-mic").textContent = st.dict.running ? "■" : "🎤";
      $("pill-target").textContent = st.dict.targetApp ? "→ " + st.dict.targetApp : "语音输入";
      $("pill-status").textContent = st.dict.status;
      return;
    }

    if (!initedForm) {
      initedForm = true;
      $("global-target").innerHTML = `<option value="auto">自动（中⇄英）</option>` +
        st.languages.map((l) => `<option value="${l.id}">${esc(l.zh)}</option>`).join("");
      $("live-lang").innerHTML = st.spokenLangs.map(([k, v]) => `<option value="${k}">${esc(v)}</option>`).join("");
      $("live-device").innerHTML = `<option value="-1">系统默认输入</option>` +
        (st.devices || []).map((d) => `<option value="${d.id}">${esc(d.name)}</option>`).join("");
      $("set-lang").value = st.settings.dictLanguage;
      $("set-output").value = st.settings.dictOutput;
      $("set-silence").value = String(st.settings.endSilence);
      $("live-silence").value = String(st.settings.endSilence);
      $("set-asr").value = st.settings.asrEngine;
      $("set-simp").checked = !!st.settings.dictSimplified;
      $("mod-dir").value = st.settings.modelsDir;
      $("mod-quant").value = st.settings.modelQuant;
      $("pr-url").value = st.settings.proofURL || "";
      if (st.settings.proofModel) {
        $("pr-model").innerHTML = `<option value="${esc(st.settings.proofModel)}">${esc(st.settings.proofModel)}</option>`;
      }
      if (!st.models.installed) switchTab("models");
    }

    $("dot-speech").className = "dot " + (st.speech.ready ? "green" : "");
    $("val-speech").textContent = st.speech.label;
    $("dot-mt").className = "dot " + (st.mt.state === "ready" ? "green" : st.mt.state === "starting" ? "orange" : st.mt.state === "failed" ? "red" : "");
    $("val-mt").textContent = st.mt.state === "ready" ? st.mt.label : st.mt.state === "starting" ? "加载中…" : st.mt.state === "failed" ? "未加载" : "按需加载";
    $("val-ram").textContent = `${st.models.availableRAMGB.toFixed(1)} GB`;

    // Dictation
    $("dict-mic-btn").classList.toggle("running", st.dict.running);
    $("dict-glyph").textContent = st.dict.running ? "■" : "🎙";
    $("dict-ring").style.transform = `scale(${1 + (st.dict.level || 0) * 0.25})`;
    $("dict-headline").textContent = st.dict.running ? "正在听你说话…" : "开口就写";
    $("dict-target-badge").textContent = st.dict.running ? (st.dict.targetApp ? "→ " + st.dict.targetApp : "等待焦点") : "跨应用输入";
    $("dict-status").textContent = st.dict.status;
    $("dict-toggle-btn").textContent = st.dict.running ? "停止输入" : "开始说话";
    const rec = st.dict.recent || [];
    if (!rec.length) {
      $("dict-recent").className = "recent-list empty";
      $("dict-recent").textContent = "尚未开始语音输入。按 Ctrl+Alt+D 或点击「开始说话」。";
    } else {
      $("dict-recent").className = "recent-list";
      $("dict-recent").innerHTML = rec.slice(-8).map((x) => `<div class="recent-item">${esc(x)}</div>`).join("");
    }

    // Live
    $("live-toggle-btn").textContent = st.live.running ? "停止" : "开始监听";
    $("live-status").textContent = st.live.status;
    const entries = st.live.entries || [];
    if (entries.length) {
      $("live-list").innerHTML = entries.map((e) => `
        <div class="entry">
          <div class="entry-src">${esc(e.source)}</div>
          <div class="entry-dst">${esc(e.translation || "…")}</div>
          <div class="entry-meta">${esc(e.time)} · ${esc(e.timing)}</div>
        </div>`).join("");
    }

    // Models
    const m = st.models;
    $("mod-disk").textContent = `可用空间 ${m.freeDiskGB.toFixed(1)} GB`;
    $("eng-status").textContent = m.engActive ? m.engStatus : (m.depsReady ? "已检测到 llama-server.exe 与 whisper-server.exe" : "尚未安装运行引擎，可一键从官方 GitHub Release 下载");
    $("eng-paths").textContent = `llama: ${m.llamaExe || "未找到"}  |  whisper: ${m.whisperExe || "未找到"}`;
    $("eng-install-btn").disabled = m.engActive;
    $("eng-err").classList.toggle("hidden", !m.engFailed);
    $("eng-err").textContent = m.engFailed || "";

    $("mod-list").innerHTML = (m.assets || []).map((a) => `
      <div class="model-row">
        <div class="model-meta">
          <div class="model-title">${esc(a.title)}</div>
          <div class="model-note">${esc(a.note)}</div>
        </div>
        <span class="mono small muted">${esc(a.sizeText)}</span>
        <span class="pill-badge ${a.exists ? "ok" : "neutral"}">${a.exists ? "已就绪" : "待下载"}</span>
      </div>`).join("");
    $("mod-dl-btn").classList.toggle("hidden", m.missingBytes === 0 || m.active);
    $("mod-dl-btn").textContent = `下载缺失模型 · ${m.missingSizeText}`;
    $("mod-cancel-btn").classList.toggle("hidden", !m.active);
    $("mod-prog-wrap").classList.toggle("hidden", !m.active);
    $("mod-prog-line").textContent = m.statusLine || "";
    const pct = Math.round((m.progress || 0) * 100);
    $("mod-prog-pct").textContent = pct + "%";
    $("mod-prog-fill").style.width = pct + "%";
    $("mod-err").classList.toggle("hidden", !m.failed);
    $("mod-err").textContent = m.failed || "";
  }

  async function poll() {
    try {
      const st = await api("/api/state");
      applyState(st);
    } catch (_) {}
  }

  poll();
  setInterval(poll, 700);
})();
