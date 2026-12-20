"""调用 Hy-MT3 翻译服务（llama-server 的 OpenAI 兼容接口），只用标准库。

后端选择（环境变量 FY_BACKEND）：
  auto  （默认）设置了 FY_MINI 且那台机器能连上就用它，否则用本机 Q4（没启动就自动启动）
  mini  只用 FY_MINI 指定的那台机器
  local 只用本机
没有设置 FY_MINI 时只用本机，不会去连局域网里的任何地址。
"""
import json
import os
import re
import subprocess
import sys
import urllib.request

# another machine on your own LAN running llama-server + Hy-MT3 (e.g. a Mac mini with Q8):
# FY_MINI=http://host:port. Unset by default, so text never leaves this Mac unless you opt in.
MINI = os.environ.get("FY_MINI", "").rstrip("/")
LOCAL = "http://127.0.0.1:8081"
MT_CMD = os.path.expanduser("~/local-ai/bin/mt")
STAMP = os.path.expanduser("~/models/hy-mt3/last_used")

# 目标语言代码 → (中文名, 英文名)
LANGS = {
    "zh": ("中文", "Chinese"), "en": ("英语", "English"), "ja": ("日语", "Japanese"),
    "ko": ("韩语", "Korean"), "fr": ("法语", "French"), "de": ("德语", "German"),
    "es": ("西班牙语", "Spanish"), "ru": ("俄语", "Russian"), "it": ("意大利语", "Italian"),
    "pt": ("葡萄牙语", "Portuguese"), "vi": ("越南语", "Vietnamese"), "th": ("泰语", "Thai"),
    "yue": ("粤语", "Cantonese"), "zh-Hant": ("繁体中文", "Traditional Chinese"),
}

CJK = re.compile(r"[一-鿿]")
LATIN = re.compile(r"[A-Za-z]")


def is_chinese(text: str) -> bool:
    cjk, latin = len(CJK.findall(text)), len(LATIN.findall(text))
    return cjk > 0 and cjk * 3 >= latin  # 一个汉字大致抵三个字母


def auto_target(text: str) -> str:
    return "en" if is_chinese(text) else "zh"


def _healthy(base: str, timeout: float) -> bool:
    try:
        with urllib.request.urlopen(base + "/health", timeout=timeout) as r:
            return b'"ok"' in r.read()
    except Exception:
        return False


def pick_backend(quiet: bool = False) -> tuple[str, str]:
    mode = os.environ.get("FY_BACKEND", "auto")
    if mode == "mini" and not MINI:
        sys.exit("FY_BACKEND=mini 需要先设置 FY_MINI=http://地址:端口")
    if mode in ("auto", "mini") and MINI and _healthy(MINI, 0.6):
        return MINI, f"局域网 {MINI}"
    if mode == "mini":
        sys.exit(f"局域网翻译服务（{MINI}）连不上")
    if not _healthy(LOCAL, 1.0):
        if not quiet:
            print("（本机翻译服务未运行，正在启动……）", file=sys.stderr)
        r = subprocess.run([MT_CMD, "start"], stdout=sys.stderr, stderr=sys.stderr)
        if r.returncode != 0:
            sys.exit("本机翻译服务启动失败，运行 mt log 查看")
    return LOCAL, "本机 Q4"


def build_prompt(text: str, target: str) -> str:
    zh_name, en_name = LANGS.get(target, (target, target))
    if target.startswith("zh") or is_chinese(text):
        return f"把下面的文本翻译成{zh_name}，不要额外解释。\n\n{text}"
    return f"Translate the following segment into {en_name}, without additional explanation.\n\n{text}"


def chunks(text: str, limit: int = 1200):
    """长文按段落切块，避免超出上下文。"""
    buf = ""
    for para in re.split(r"(\n\s*\n)", text):
        if len(buf) + len(para) > limit and buf.strip():
            yield buf
            buf = ""
        buf += para
    if buf.strip():
        yield buf


def translate_stream(text: str, target: str, base: str):
    """逐段生成译文片段（流式）。"""
    if base == LOCAL:  # 告诉 mt 的看门狗：还有人在用
        try:
            os.utime(STAMP)
        except OSError:
            open(STAMP, "a").close()
    body = {
        "messages": [{"role": "user", "content": build_prompt(text.strip(), target)}],
        "stream": True,
        "temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05,
        "max_tokens": 2048,
    }
    req = urllib.request.Request(
        base + "/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=300) as r:
        for raw in r:
            line = raw.decode("utf-8", "ignore").strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                break
            try:
                delta = json.loads(data)["choices"][0]["delta"].get("content")
            except (KeyError, IndexError, json.JSONDecodeError):
                continue
            if delta:
                yield delta


def translate(text: str, target: str, base: str) -> str:
    return "".join(translate_stream(text, target, base)).strip()
