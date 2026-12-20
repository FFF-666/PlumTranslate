#!/bin/zsh
# A/B test of the speech-to-text model for 语音输入 / 实时语音:
#   A = Whisper large-v3-turbo q5_0 on whisper-server (what the app uses now, same request settings)
#   B = Qwen3-ASR-1.7B Q8_0 on llama-server (needs llama.cpp >= 1.2.0)
# Test speech is made with `say` (several voices), plus a copy of each clip with background noise.
# Prints character error rate (Chinese) / word error rate (English), time per clip and peak memory.
# Runs only on this Mac, on its own ports (18190 / 18191); the app's servers are not touched.
#   ./run.sh               full run
#   ./run.sh --quick       one voice per language, no noisy copies
set -e
cd "$(dirname "$0")"
W=${KEEP:-$(mktemp -d)}
[[ -z $KEEP ]] && trap 'kill $WP $QP 2>/dev/null; rm -rf $W' EXIT || trap 'kill $WP $QP 2>/dev/null' EXIT
WHISPER=${WHISPER:-$HOME/models/whisper/ggml-large-v3-turbo-q5_0.bin}
QWEN=${QWEN:-$HOME/models/qwen3-asr/Qwen3-ASR-1.7B-Q8_0.gguf}
QWEN_MM=${QWEN_MM:-$HOME/models/qwen3-asr/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf}
for f in $WHISPER $QWEN $QWEN_MM; do [[ -f $f ]] || { echo "missing $f"; exit 1; }; done

python3 gen.py "$W" ${1:-}

wait_up() { for i in {1..120}; do curl -s -m 1 "$1" >/dev/null 2>&1 && return 0; sleep 0.5; done; echo "server did not start: $1"; exit 1; }

# A: whisper-server, same flags as the app (main.swift)
/opt/homebrew/bin/whisper-server -m $WHISPER --host 127.0.0.1 --port 18190 -t 4 -nf -l auto >$W/whisper.log 2>&1 &
WP=$!
wait_up http://127.0.0.1:18190/
python3 bench.py "$W" whisper http://127.0.0.1:18190 $WP

kill $WP; wait $WP 2>/dev/null || true; WP=

# B: llama-server with Qwen3-ASR
/opt/homebrew/bin/llama-server -m $QWEN --mmproj $QWEN_MM --host 127.0.0.1 --port 18191 \
  -ngl 99 -c 1024 -b 512 -ub 512 -np 1 --temp 0 >$W/qwen.log 2>&1 &
QP=$!
wait_up http://127.0.0.1:18191/health
python3 bench.py "$W" qwen http://127.0.0.1:18191 $QP

python3 report.py "$W"
