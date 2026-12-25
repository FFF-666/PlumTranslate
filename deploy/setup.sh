#!/bin/zsh
# One-shot setup on an Apple Silicon Mac: tools, models (checksum-verified), app.
# Models: Hy-MT3-7B (translation), Qwen3-ASR-1.7B (speech, 2.5 GB), Whisper large-v3-turbo (speech fallback, 0.6 GB).
#   ./deploy/setup.sh q8     16 GB machine used mainly for translation (Mac mini): Hy-MT3-7B Q8_0, 8.7 GB
#   ./deploy/setup.sh q4     everyday laptop (MacBook Air): Hy-MT3-7B Q4_K_M, 5.1 GB
# Models already present with the right checksum are not downloaded again.
set -e
QUANT=${1:-q4}
REPO_DIR=${0:A:h:h}
MIRROR=${HF_BASE:-https://hf-mirror.com}   # set HF_BASE=https://huggingface.co to use the official host

case $QUANT in
  q8) MT_FILE=Hy-MT3-7B-Q8_0.gguf;   MT_SHA=f116ef733c802630375183ba5f6c8f92506f2d354ed708f5b2b9efb7cf621849 ;;
  q4) MT_FILE=Hy-MT3-7B-Q4_K_M.gguf; MT_SHA=e08a5098918c6615e1a84fbe714637237bfdc832e17761bdde4bb65878eb17c9 ;;
  *)  echo "用法：setup.sh q8|q4"; exit 1 ;;
esac
WH_FILE=ggml-large-v3-turbo-q5_0.bin
WH_SHA=394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2
# Speech recognition used by default (much better Chinese than Whisper); Whisper stays as the fallback.
ASR_REPO=ggml-org/Qwen3-ASR-1.7B-GGUF
ASR_FILE=Qwen3-ASR-1.7B-Q8_0.gguf
ASR_SHA=cd5f5ce9d7c9c03ff47d54d7f2726e63a39e61e3001640c5d08b6e4d3aed1e6d
ASR_MM=mmproj-Qwen3-ASR-1.7B-Q8_0.gguf
ASR_MM_SHA=24eaf9a96fa94fe36ed0c1de68d44cccdb3f2229ee614e5b1b5bab951bc37883

fetch() {  # fetch <url> <dest> <sha256>
  local url=$1 dest=$2 sha=$3
  if [[ -f $dest ]] && [[ $(shasum -a 256 $dest | cut -d' ' -f1) == $sha ]]; then
    echo "✓ 已有且校验通过：${dest:t}"; return
  fi
  echo "↓ 下载 ${dest:t}"
  mkdir -p ${dest:h}
  # resume an interrupted download; if the mirror keeps failing, finish it from huggingface.co
  curl -L --fail --retry 5 -C - -o $dest $url ||
    curl -L --fail --retry 5 -C - -o $dest ${url/$MIRROR/https://huggingface.co}
  [[ $(shasum -a 256 $dest | cut -d' ' -f1) == $sha ]] || { echo "✗ 校验失败：$dest"; exit 1; }
  echo "✓ 校验通过：${dest:t}"
}

echo "== 1/3 安装 llama.cpp、whisper.cpp"
HOMEBREW_NO_AUTO_UPDATE=1 brew install llama.cpp whisper.cpp
# Qwen3-ASR needs llama.cpp 1.2.0 or newer
if ! printf '1.2.0\n%s\n' "$(brew list --versions llama.cpp | awk '{print $2}')" | sort -V -C; then
  HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade llama.cpp
fi

echo "== 2/3 下载模型（来源：$MIRROR）"
fetch $MIRROR/tencent/Hy-MT3-7B-GGUF/resolve/main/$MT_FILE ~/models/hy-mt3/$MT_FILE $MT_SHA
fetch $MIRROR/ggerganov/whisper.cpp/resolve/main/$WH_FILE ~/models/whisper/$WH_FILE $WH_SHA
fetch $MIRROR/$ASR_REPO/resolve/main/$ASR_FILE ~/models/qwen3-asr/$ASR_FILE $ASR_SHA
fetch $MIRROR/$ASR_REPO/resolve/main/$ASR_MM ~/models/qwen3-asr/$ASR_MM $ASR_MM_SHA

echo "== 3/3 编译并安装 梅花转译.app"
$REPO_DIR/deploy/signing-cert.sh   # fixed signature: the Accessibility grant survives rebuilds
$REPO_DIR/app/build.sh
echo "完成。双击「应用程序」里的「梅花转译」即可使用。语音输入要在「系统设置 → 隐私与安全性 → 辅助功能」里打开梅花转译。"
