# 本机 AI：实时字幕 · 实时翻译 · 文字翻译

终端版本的梅花翻译。音频和文字全程只在本机；只有你设置了 `FY_MINI` 时，翻译才会发给你指定的那台局域网机器，不上传到外网。

## 安装

先运行仓库根目录的 `./deploy/setup.sh q4`（装 `llama.cpp`、`whisper-cpp`，下载 Hy-MT3 Q4_K_M 和 Whisper 模型；`mt` 用的是 Q4_K_M），再把脚本放到固定位置：

```bash
mkdir -p ~/local-ai/bin ~/local-ai/lib ~/.local/bin
cp cli/bin/* ~/local-ai/bin/ && cp cli/lib/hymt.py ~/local-ai/lib/
ln -sf ~/local-ai/bin/{fy,fy-live,zimu,mt} ~/.local/bin/   # ~/.local/bin 要在 PATH 里
```

## 四个命令（在任意终端里输入）

| 命令 | 作用 |
|---|---|
| `fy "要翻译的文字"` | 文字翻译：中文译成英文，其他语言译成中文。`-t ja` 指定目标语言 |
| `fy -c` | 翻译剪贴板里的文字，译文自动放回剪贴板 |
| `zimu` / `zimu en` / `zimu zh` | 麦克风实时字幕。加 `--save` 会同时存成文字 |
| `fy-live` / `fy-live -l en` | 实时语音翻译：每说完一句，就显示原文和译文。加 `--save` 存双语记录 |
| `mt start` / `mt stop` / `mt status` | 启动、停止或查看本机翻译服务 |

- 第一次运行 `zimu` 或 `fy-live` 时，macOS 会请求**麦克风权限**，要点「允许」。如果点了拒绝，到「系统设置 → 隐私与安全性 → 麦克风」里打开终端的权限。
- `fy-live` 每句话说完要**停顿一下**，它根据停顿判断这句话说完了。
- 存下来的记录在 `~/local-ai/transcripts/`。

## 翻译走哪台机器
默认只用**本机**（`127.0.0.1:8081`，Hy-MT3-7B **Q4_K_M**），服务没运行会自动启动。

如果局域网里另有一台机器跑着 `llama-server` + Hy-MT3（比如一台内存更大、跑 **Q8** 的 Mac mini），可以设置 `export FY_MINI=http://地址:端口`。之后（`FY_BACKEND=auto`）：
1. 先连 `FY_MINI` 那台：质量更好，也不占本机内存
2. 连不上（不在家，或那台机器睡眠了）就回到本机

用 `FY_BACKEND=local fy ...` 强制用本机，用 `FY_BACKEND=mini` 强制只用 `FY_MINI` 那台。没设置 `FY_MINI` 时不会连任何局域网地址。

本机服务运行时约占 **5GB 内存**，每秒约生成 9 个字词（token），一句话 2–3 秒。**空闲 15 分钟后自动关闭**，释放内存；下次 `fy` 会自动重新启动，第一句要多等大约 8 秒。也可以随时 `mt stop` 手动关掉。

## 2026-12-04 测试结果
- 转写：中英文语音片段识别全对，语言自动判断正确，输出简体中文
- 翻译：中→英、英→中、中→日正确；剪贴板模式正常；空闲自动关闭后能自动重启
- `fy-live` 用模拟的转写输出测过，解析和翻译都正常，`[BLANK_AUDIO]` 这类静音标记会被过滤。**真实麦克风还没测**（要你在终端里运行，并允许麦克风权限）

## 文件位置
| 内容 | 路径 |
|---|---|
| 脚本 | `~/local-ai/bin/`（已链接到 `~/.local/bin/`） |
| 翻译模型 | `~/models/hy-mt3/Hy-MT3-7B-Q4_K_M.gguf`（腾讯 Hy-MT3-7B，经 hf-mirror 下载） |
| 语音模型 | `~/models/whisper/ggml-large-v3-turbo-q5_0.bin`（Whisper large-v3-turbo，5-bit 量化） |
| 翻译服务日志 | `~/models/hy-mt3/logs/server.log` |
| 程序 | Homebrew 的 `llama.cpp` 1.1.0、`whisper-cpp` 1.9.6 |

## 卸载
```bash
mt stop; rm -rf ~/local-ai ~/models/hy-mt3 ~/models/whisper ~/.local/bin/{fy,fy-live,zimu,mt}; brew uninstall whisper-cpp llama.cpp
```
