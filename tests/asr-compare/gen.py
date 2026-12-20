"""Make the test clips: each sentence read by several macOS voices, 16 kHz mono WAV, plus a noisy copy.

Writes <dir>/clips.json: [{id, lang, voice, noisy, ref, wav}]."""
import array, json, math, os, random, subprocess, sys, wave

out = sys.argv[1]
quick = len(sys.argv) > 2 and sys.argv[2] == "--quick"

ZH = [
    "我们下周一上午十点在三楼会议室开项目启动会。",
    "请把第二季度的销售数据整理成表格，周五之前发给我。",
    "这个方案的预算大约是十二万五千元，比去年少了百分之八。",
    "明天早上七点半出发，记得带上身份证和充电器。",
    "新版本修复了登录页面偶尔卡住的问题。",
    "会议纪要已经上传到共享文件夹，大家有空看一下。",
    "他建议我们先做一个小规模的试点，再决定是否推广。",
    "图书馆周末的开放时间调整为上午九点到晚上八点。",
    "请在合同的第三页签字，并注明日期。",
    "天气预报说今晚有中到大雨，出门记得带伞。",
    "我把PPT的第五页改好了，你再看一下。",
    "下午三点的视频会议改到四点。",
]
EN = [
    "The quarterly report is ready for review.",
    "Please send your comments before Friday afternoon.",
    "Our flight leaves at seven forty five from gate twelve.",
    "The new version fixes a bug on the login page.",
    "Let's schedule a short call to go over the budget.",
    "I'll forward the meeting notes to the whole team.",
]
VOICES = {
    "zh": ["Tingting", "Yue (Premium)", "Reed (中文（中国大陆）)", "Grandpa (中文（中国大陆）)"],
    "en": ["Samantha", "Reed (英语（美国）)", "Grandma (英语（美国）)"],
}
if quick:
    VOICES = {k: v[:1] for k, v in VOICES.items()}


def read(path):
    with wave.open(path) as w:
        a = array.array("h", w.readframes(w.getnframes()))
    return a


def write(path, a):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
        w.writeframes(a.tobytes())


def noisy(a, snr_db=12, seed=0):
    """Add brown-ish noise (like a fan / room hum) at the given signal-to-noise ratio, 0.4 s lead-in."""
    rnd = random.Random(seed)
    lead = array.array("h", [0] * 6400)
    sig = lead + a + array.array("h", [0] * 3200)
    p_sig = sum(x * x for x in a) / max(1, len(a))
    n, last = [], 0.0
    for _ in range(len(sig)):
        last = 0.97 * last + rnd.gauss(0, 1)
        n.append(last)
    p_n = sum(x * x for x in n) / len(n)
    k = math.sqrt(p_sig / (p_n * 10 ** (snr_db / 10)))
    return array.array("h", [max(-32768, min(32767, int(s + k * v))) for s, v in zip(sig, n)])


clips = []
for lang, sents in (("zh", ZH), ("en", EN)):
    for vi, voice in enumerate(VOICES[lang]):
        for si, text in enumerate(sents):
            cid = f"{lang}{si:02d}v{vi}"
            aiff, wav = f"{out}/{cid}.aiff", f"{out}/{cid}.wav"
            subprocess.run(["say", "-v", voice, "-o", aiff, text], check=True)
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav], check=True)
            os.remove(aiff)
            clips.append(dict(id=cid, lang=lang, voice=voice, noisy=False, ref=text, wav=wav))
            if not quick:
                nwav = f"{out}/{cid}n.wav"
                write(nwav, noisy(read(wav), seed=si * 10 + vi))
                clips.append(dict(id=cid + "n", lang=lang, voice=voice, noisy=True, ref=text, wav=nwav))
json.dump(clips, open(f"{out}/clips.json", "w"), ensure_ascii=False, indent=1)
print(f"{len(clips)} clips in {out}")
