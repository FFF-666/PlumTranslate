#!/bin/zsh
# Offline check of 语音输入 (dictation): speech → the app's own Segmenter → the app's recogniser
# (Qwen3-ASR or Whisper, same settings as the app) → the app's clean-up → what would be typed.
# Uses the exact code from app/main.swift and app/Dictation.swift. Nothing is typed anywhere.
#   ./run.sh                 generate Chinese + English test speech with `say` and check it
#   ./run.sh my.wav zh       check your own recording (language: auto | zh | en)
#   ASR=whisper ./run.sh     pick the model like the app's 「语音识别模型」 menu: auto (default) | qwen | whisper
# Needs the models from deploy/setup.sh: Qwen3-ASR ~3 GB of memory while it runs, Whisper ~1 GB.
set -e
cd "$(dirname "$0")"
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
python3 - "$W" <<'P'
import sys, re
m = open('../../app/main.swift').read()
d = open('../../app/Dictation.swift').read()
def cut(src, a, b): return src[src.index(a):src.index(b)]
code = [
    cut(m, 'func isChinese(', 'func resolveTarget('),
    cut(m, '/// Memory that can be handed out', 'struct Lang:'),
    cut(m, 'func debugLog(', '/// Microphone → 16 kHz'),
    cut(d, '/// Words that act as commands', '@MainActor\nfinal class Dictation'),
]
head = '''import Foundation
import AVFoundation
import AppKit
import Carbon.HIToolbox
import Combine
enum Config {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let whisperServer = "/opt/homebrew/bin/whisper-server"
    static let whisperPort = 18090
    static let whisperModel = home + "/models/whisper/ggml-large-v3-turbo-q5_0.bin"
    static let llamaServer = "/opt/homebrew/bin/llama-server"
    static let asrModel = home + "/models/qwen3-asr/Qwen3-ASR-1.7B-Q8_0.gguf"
    static let asrProjector = home + "/models/qwen3-asr/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf"
    static let asrPort = 18091
    static var asrInstalled: Bool {
        FileManager.default.fileExists(atPath: asrModel) && FileManager.default.fileExists(atPath: asrProjector)
    }
    static let logDir = NSTemporaryDirectory()
}
let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
    return URLSession(configuration: c)
}()
'''
open(sys.argv[1] + '/harness.swift', 'w').write(head + '\n'.join(code) + open('driver.swift').read())
P
xcrun swiftc -O -parse-as-library $W/harness.swift -o $W/harness 2>&1 | grep -E "error" && exit 1 || true
if [[ -n $1 ]]; then
  $W/harness "$1" "${2:-auto}" -asrEngine ${ASR:-auto}
else
  say -v Tingting -o $W/zh.aiff "我们下周一上午十点在三楼会议室开项目启动会。[[slnc 900]]请大家提前准备好各自负责部分的进度说明。[[slnc 900]]换行[[slnc 900]]会议预计一个小时左右。"
  say -v Samantha -o $W/en.aiff "The quarterly report is ready for review. [[slnc 900]] Please send your comments before Friday. [[slnc 900]] New line."
  afconvert -f WAVE -d LEI16@16000 -c 1 $W/zh.aiff $W/zh.wav
  afconvert -f WAVE -d LEI16@16000 -c 1 $W/en.aiff $W/en.wav
  echo "== 中文（说中文）"; $W/harness $W/zh.wav zh -asrEngine ${ASR:-auto}
  echo "== English (说英文)"; $W/harness $W/en.wav en -asrEngine ${ASR:-auto}
  echo "== 中文（自动识别）"; $W/harness $W/zh.wav auto -asrEngine ${ASR:-auto}
fi
