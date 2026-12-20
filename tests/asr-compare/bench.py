"""Send every clip to one engine; write <dir>/<engine>.json with text, seconds and peak memory.

  bench.py <dir> whisper http://127.0.0.1:18190 <pid>
  bench.py <dir> qwen    http://127.0.0.1:18191 <pid>
"""
import base64, json, subprocess, sys, threading, time, urllib.request, uuid, wave

out, engine, base, pid = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
clips = json.load(open(f"{out}/clips.json"))
# the app's own Whisper prompt per language (Dictation.swift dictationPrompt)
PROMPT = {"zh": "以下是普通话的句子，使用简体中文，并带有标点符号。", "en": "Hello. This is a dictated sentence, with punctuation."}
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # never through a proxy


def seconds(path):
    with wave.open(path) as w:
        return w.getnframes() / w.getframerate()


def bucket(secs):  # main.swift Whisper.bucket
    need = int(secs * 50 * 1.15) + 64
    return next((b for b in (384, 512, 768, 1500) if b >= need), 1500)


def multipart(fields, wav_path):
    b = "plum" + uuid.uuid4().hex
    body = b""
    for k, v in fields.items():
        body += f'--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
    body += f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\nContent-Type: audio/wav\r\n\r\n'.encode()
    body += open(wav_path, "rb").read() + f"\r\n--{b}--\r\n".encode()
    return body, f"multipart/form-data; boundary={b}"


def post(url, body, ctype):
    req = urllib.request.Request(url, data=body, headers={"Content-Type": ctype})
    with opener.open(req, timeout=120) as r:
        return json.loads(r.read())


def whisper(c):
    body, ct = multipart({"response_format": "json", "temperature": "0.0", "temperature_inc": "0.0",
                          "language": c["lang"], "audio_ctx": str(bucket(seconds(c["wav"]))),
                          "prompt": PROMPT[c["lang"]]}, c["wav"])
    r = post(base + "/inference", body, ct)
    return " ".join(l.strip() for l in r.get("text", "").splitlines() if l.strip())


def qwen(c):
    audio = base64.b64encode(open(c["wav"], "rb").read()).decode()
    msg = {"role": "user", "content": [{"type": "input_audio", "input_audio": {"data": audio, "format": "wav"}}]}
    r = post(base + "/v1/chat/completions",
             json.dumps({"messages": [msg], "temperature": 0, "max_tokens": 256}).encode(), "application/json")
    text = r["choices"][0]["message"]["content"]
    # Qwen3-ASR answers "language Chinese<asr_text>……"
    return text.split("<asr_text>", 1)[-1].strip()


run = whisper if engine == "whisper" else qwen
peak = [0]
stop = threading.Event()


def sample():
    while not stop.is_set():
        try:
            rss = int(subprocess.run(["ps", "-o", "rss=", "-p", pid], capture_output=True, text=True).stdout.strip() or 0)
            peak[0] = max(peak[0], rss)
        except ValueError:
            pass
        time.sleep(0.2)


threading.Thread(target=sample, daemon=True).start()
run(clips[0])  # warm-up, not counted
res = []
for c in clips:
    t = time.perf_counter()
    try:
        text = run(c)
    except Exception as e:  # keep going; the report shows it
        text = f"<error {e}>"
    res.append(dict(id=c["id"], text=text, sec=round(time.perf_counter() - t, 3), audio=round(seconds(c["wav"]), 2)))
    print(f"{engine} {c['id']:8} {res[-1]['sec']:5.2f}s  {text}", flush=True)
stop.set()
json.dump(dict(engine=engine, peak_rss_mb=round(peak[0] / 1024), results=res),
          open(f"{out}/{engine}.json", "w"), ensure_ascii=False, indent=1)
