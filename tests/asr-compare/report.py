"""Compare the engines: error rate (Chinese by character, English by word), speed and memory.

Both hypotheses and references are normalised the same way before scoring: punctuation and spaces
dropped, Arabic numbers read out (10 → 十, 7:30 → 七点半, 8% → 百分之八; English 12 → twelve), and
traditional characters turned into simplified ones (the app does that too)."""
import json, re, statistics, subprocess, sys

out = sys.argv[1]
clips = {c["id"]: c for c in json.load(open(f"{out}/clips.json"))}
runs = [json.load(open(f"{out}/{e}.json")) for e in ("whisper", "qwen")]

D = "零一二三四五六七八九"


def zh_int(n):
    if n == 0:
        return "零"
    if n >= 10000:
        hi, lo = divmod(n, 10000)
        return zh_int(hi) + "万" + (("零" if lo < 1000 else "") + zh_int(lo) if lo else "")
    s, zero = "", False
    for v, u in ((1000, "千"), (100, "百"), (10, "十"), (1, "")):
        d, n = divmod(n, v)
        if d:
            s += ("零" if zero and s else "") + D[d] + u
            zero = False
        else:
            zero = True
    return s[1:] if s.startswith("一十") else s


def zh_norm(t):
    t = re.sub(r"(\d+)[:：]30", lambda m: zh_int(int(m[1])) + "点半", t)
    t = re.sub(r"(\d+)[:：](\d+)", lambda m: zh_int(int(m[1])) + "点" + zh_int(int(m[2])), t)
    t = re.sub(r"(\d+(?:\.\d+)?)%", lambda m: "百分之" + m[1], t)
    t = re.sub(r"(\d+)\.(\d+)万", lambda m: zh_int(int(m[1]) * 10000 + int(m[2].ljust(4, "0")[:4])), t)
    t = re.sub(r"\d+", lambda m: zh_int(int(m[0])), t)
    return re.sub(r"[\W_]+", "", t).lower()


EN = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = "_ _ twenty thirty forty fifty sixty seventy eighty ninety".split()


def en_int(n):
    if n < 20:
        return EN[n]
    if n < 100:
        return TENS[n // 10] + ("" if n % 10 == 0 else " " + EN[n % 10])
    return str(n)


def en_norm(t):
    t = t.lower().replace("'", "")
    t = re.sub(r"(\d+):(\d+)", lambda m: en_int(int(m[1])) + " " + en_int(int(m[2])), t)
    t = re.sub(r"\d+", lambda m: en_int(int(m[0])), t)
    t = t.replace("-", " ")
    return re.sub(r"[^a-z ]+", " ", t).split()


def dist(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def simplify(texts):
    """Traditional → simplified with the same macOS transform the app uses."""
    src = 'import Foundation\nwhile let l = readLine() { print(l.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? l) }'
    open(f"{out}/hans.swift", "w").write(src)
    r = subprocess.run(["swift", f"{out}/hans.swift"], input="\n".join(t.replace("\n", " ") for t in texts),
                       capture_output=True, text=True)
    lines = r.stdout.split("\n")
    return lines[: len(texts)] if r.returncode == 0 and len(lines) >= len(texts) else texts


table = {}
for run in runs:
    texts = simplify([r["text"] for r in run["results"]])
    for r, t in zip(run["results"], texts):
        c = clips[r["id"]]
        if c["lang"] == "zh":
            ref, hyp = zh_norm(c["ref"]), zh_norm(t)
        else:
            ref, hyp = en_norm(c["ref"]), en_norm(t)
        r.update(hyp=t, err=dist(ref, hyp), n=len(ref))
    table[run["engine"]] = run

print("\n## 结果（越低越好）\n")
print("| | Whisper turbo q5_0 | Qwen3-ASR-1.7B Q8_0 |\n|---|---|---|")


def rate(run, lang, noisy):
    rs = [r for r in run["results"] if clips[r["id"]]["lang"] == lang and clips[r["id"]]["noisy"] == noisy]
    if not rs:
        return "—"
    return f"{100 * sum(r['err'] for r in rs) / sum(r['n'] for r in rs):.1f}%（{sum(1 for r in rs if r['err'] == 0)}/{len(rs)} 句全对）"


for lang, name in (("zh", "中文字错率"), ("en", "英文词错率")):
    for noisy in (False, True):
        cells = [rate(table[e], lang, noisy) for e in ("whisper", "qwen")]
        if cells[0] != "—":
            print(f"| {name}（{'加噪声' if noisy else '干净'}） | {cells[0]} | {cells[1]} |")
for label, f in (("每句耗时 中位数", lambda xs: statistics.median(xs)),
                 ("每句耗时 最慢 10%", lambda xs: sorted(xs)[int(len(xs) * 0.9)])):
    print(f"| {label} | " + " | ".join(f"{f([r['sec'] for r in table[e]['results']]):.2f} 秒" for e in ("whisper", "qwen")) + " |")
print("| 服务进程内存峰值 | " + " | ".join(f"{table[e]['peak_rss_mb']} MB" for e in ("whisper", "qwen")) + " |")

print("\n## 两边不一样的句子（干净音频）\n")
for r0, r1 in zip(table["whisper"]["results"], table["qwen"]["results"]):
    c = clips[r0["id"]]
    if c["noisy"] or (r0["err"] == 0 and r1["err"] == 0):
        continue
    print(f"- `{r0['id']}` {c['voice']}\n  - 原文：{c['ref']}\n  - Whisper（错 {r0['err']}）：{r0['hyp']}\n  - Qwen（错 {r1['err']}）：{r1['hyp']}")
json.dump(table, open(f"{out}/scored.json", "w"), ensure_ascii=False, indent=1)
