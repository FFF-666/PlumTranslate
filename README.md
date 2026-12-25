<p align="center"><a href="icons/original-B/AppIcon-1024.png"><img src="icons/original-B/AppIcon-1024.png" width="144" alt="梅花转译图标：水墨梅花，左上角一枚「译」字印章。点按看原图"></a></p>
<h1 align="center">梅花转译 · Plum Translate</h1>
<p align="center"><b>开口就写：光标在哪，话就写到哪。</b><br>Mac 上任何能打字的地方，都能用语音转文字。Pages、Word、浏览器、聊天软件都行；本机识别、本机翻译，不上传。</p>
<p align="center">macOS 2.5.3 + Windows 2.5.0 正式发布（语音输入优先 · 本机离线）</p>
<p align="center">图标：<a href="icons/original-B/AppIcon-1024.png">PNG 1024</a>　｜　<a href="icons/original-B/AppIcon.icns">ICNS</a>　｜　<a href="icons/original-B/icon_B.svg">SVG 原稿</a>　｜　<a href="icons/current-pixel-B/AppIcon-1024.png">备用：像素 96 格</a></p>

![语音输入：默认首页](docs/screenshots/voice-input.png)

## 语音输入，先看这里

**跨应用，不是只在这个软件里**：Pages、Word、备忘录、邮件、浏览器、聊天软件……只要那个地方能打字，就能把话说进去。不用切窗口，也不用先把文字复制来复制去。

- 默认首页就是「语音输入」：点一下大麦克风，或在任何地方按 **⌃⌥D**。
- 把光标放进要写的文档，说一句、稍停一下，识别出的文字直接出现在光标处。
- 一句一停，自动断句、补标点；中文默认转简体。说「换行」「另起一段」「撤销」就是按键。
- 不想开主窗口时，点「语音输入小条」：一条总在最前面的小悬浮条，可以拖到任何位置。
- 语音识别用本机 Qwen3-ASR-1.7B（Whisper 备用），只监听 127.0.0.1。

![语音输入小条浮在 Pages 上](docs/screenshots/dictation-over-pages.png)

| 功能 | 做什么 | 用的模型 |
|---|---|---|
| [语音输入](#语音输入默认首页) | **在任何 App 里说，文字直接输入到光标处** | Qwen3-ASR-1.7B（或 Whisper） |
| [实时语音](#实时语音) | 边说边出原文和译文，适合会议、视频 | Qwen3-ASR-1.7B（或 Whisper）+ Hy-MT3 |
| [文字翻译](#文字翻译) | 中英互译，也能译成其他 100 多种语言 | 腾讯 Hy-MT3-7B |
| [校对选中文字](#校对选中文字) | 在任何 App 里选中一段文字，一键校对并替换 | 你局域网里的大模型 |
| [文档校对](#文档校对) | 打开 txt / md / rtf / docx，标出修改，另存为 docx | 你局域网里的大模型 |
| [本机模型](#本机模型) | 看模型装没装、下载缺失的；首次安装自动下载 | — |

## 目录

- [安装](#安装) · [使用](#使用)：[语音输入](#语音输入默认首页) · [实时语音](#实时语音) · [文字翻译](#文字翻译) · [语音输入悬浮窗](#语音输入悬浮窗) · [校对选中文字](#校对选中文字) · [文档校对](#文档校对) · [本机模型](#本机模型) · [内存不够时](#内存不够时)
- [权限](#权限) · [URL 命令](#url-命令) · [隐私](#隐私)
- [模型](#模型) · [运行方式和资源占用](#运行方式和资源占用) · [实时语音怎么做到快](#实时语音怎么做到快)
- [本地模型部署与封装](docs/本地模型部署与封装.md)
- [命令行工具](#命令行工具) · [测试](#测试) · [仓库结构](#仓库结构) · [已知问题](#已知问题) · [许可证](#许可证)

<p align="center">
  <a href="https://github.com/FFF-666/PlumTranslate/releases/tag/v2.5.3"><b>下载 macOS 安装包 (.pkg)</b></a>　｜　
  <a href="https://github.com/FFF-666/PlumTranslate/releases/tag/v2.5.3"><b>下载 Windows 安装包 (.exe / .zip)</b></a>　｜　
  <a href="#安装与版本选择">安装命令</a>　｜　
  <a href="docs/本地模型部署与封装.md">模型部署说明</a>
</p>

## 安装与版本选择

### 我该下载哪一个？

| 你的设备 / 系统 | 应该下载 | 说明 |
|---|---|---|
| **Mac（M1 / M2 / M3 / M4，Apple Silicon，macOS 13+）** | `PlumTranslate-2.5.3.pkg` | 原生 SwiftUI 应用；恢复 Qwen3-ASR 默认命中与点击开始自动收起主窗切悬浮小条 |
| **Mac（Intel x86_64）** | 暂不支持预编译包 | Qwen3-ASR / Hy-MT3 依赖 Apple Silicon 统一内存与 Metal 加速 |
| **Windows 10 / 11（64 位，x64）· 推荐安装版** | `PlumTranslate-2.5.0-windows-x64-setup.exe` | 安装到用户目录，带开始菜单/桌面快捷方式和卸载程序（无需管理员权限） |
| **Windows 10 / 11（64 位，x64）· 便携版** | `PlumTranslate-2.5.0-windows-x64.zip` | 解压即用，双击 `PlumTranslate.exe`；首次运行可自定义模型存放盘符（如 `D:\models`） |

> [!NOTE]
> 安装包均**不包含**数 GB 的模型权重（保持安装包在 1.5–3.5 MB 左右）。打开软件后，在「本机模型」页可一键下载校验后的模型（默认走 `hf-mirror.com`，失败自动切换 `huggingface.co`，逐个核对 SHA-256）。Windows 版同时支持一键从官方 GitHub Release 下载 `llama.cpp`（Vulkan / CUDA 12.4 / CPU）和 `whisper.cpp` 运行引擎。

### 方式一：下载安装包（推荐）

前往 [PlumTranslate Releases v2.5.3](https://github.com/FFF-666/PlumTranslate/releases/tag/v2.5.3) 下载对应安装包，并用下列命令校验 SHA-256：

**macOS（Apple Silicon）：**
```bash
curl -LO https://github.com/FFF-666/PlumTranslate/releases/download/v2.5.3/PlumTranslate-2.5.3.pkg
curl -LO https://github.com/FFF-666/PlumTranslate/releases/download/v2.5.3/PlumTranslate-2.5.3.pkg.sha256
shasum -a 256 -c PlumTranslate-2.5.3.pkg.sha256
# 双击 PlumTranslate-2.5.3.pkg 安装（未公证时右键「打开」或在「隐私与安全性」中放行）
# 若系统设置里「辅助功能」开关已开但仍显示「待授权」（旧签名残留），在软件内点「重置旧记录」或运行：
# tccutil reset Accessibility local.plum.translate
```

**Windows 10 / 11（PowerShell）：**
```powershell
Invoke-WebRequest -Uri "https://github.com/FFF-666/PlumTranslate/releases/download/v2.5.3/PlumTranslate-2.5.0-windows-x64-setup.exe" -OutFile "PlumTranslate-2.5.0-windows-x64-setup.exe"
Get-FileHash -Algorithm SHA256 .\PlumTranslate-2.5.0-windows-x64-setup.exe
# 与 Release 中的 SHA256SUMS.txt 核对一致后双击运行（也可解压 .zip 便携版直接运行 PlumTranslate.exe）
```

> 本机打包未做 Apple Developer ID 公证 / Windows EV 代码签名。macOS 首次打开若被 Gatekeeper 拦，右键「打开」或到「系统设置 → 隐私与安全性」放行；Windows 首次运行若弹出 SmartScreen 提示，核对哈希无误后点「更多信息 → 仍要运行」。

### 方式二：从源码构建

**macOS（Apple Silicon，需 Homebrew 与 Xcode Command Line Tools）：**

```bash
git clone https://github.com/FFF-666/PlumTranslate.git && cd PlumTranslate
./deploy/setup.sh q4   # 16 GB 笔记本：翻译模型 Q4_K_M（4.8 GB）
./deploy/setup.sh q8   # 内存充足机器：翻译模型 Q8_0（8.1 GB）
```

**Windows（Go 1.23+ 与 NSIS，支持在 macOS/Linux 上交叉编译）：**

```bash
git clone https://github.com/FFF-666/PlumTranslate.git && cd PlumTranslate/windows
./build.sh             # 运行 Go 单元测试、交叉编译 .exe、打便携 .zip 与 NSIS 安装包
```

`setup.sh` 会做这几件事：

1. 用 Homebrew 装 `llama.cpp`（至少 1.2.0）和 `whisper.cpp`；
2. 下载模型，并逐个核对 SHA-256（和 Hugging Face 上的官方文件一致）：Hy-MT3-7B、Qwen3-ASR-1.7B（2.5 GB）、Whisper large-v3-turbo（0.6 GB）。默认走 hf-mirror.com，失败时自动改走 huggingface.co；想直接走官方源：`HF_BASE=https://huggingface.co ./deploy/setup.sh q4`；
3. 建一个只在本机用的代码签名证书（见[权限](#权限)），编译 App，装进「应用程序」。

已经下载过、校验也通过的模型不会重新下载。

之后只想重新编译 App：

```bash
./app/build.sh                                               # 默认图标：水墨梅花矢量版
ICON=../icons/current-pixel-B/AppIcon.icns ./app/build.sh    # 换成 96 格像素版图标
```

## 使用

打开「应用程序」里的「梅花转译」。左侧是功能导航：**语音输入（默认）**、实时语音、文字翻译、文档校对、本机模型；右上角的「语音输入小条」按钮打开悬浮窗。

为了省内存，打开 App 时**不加载**翻译模型，第一次用到时才加载（约 10–20 秒），闲置 10 分钟后自动卸载。侧栏底部会显示语音识别 / 翻译模型当前是否已加载。

### 语音输入（默认首页）

![语音输入：默认首页](docs/screenshots/voice-input.png)

1. 打开任何能打字的 App，把光标放进输入框。
2. 回首页点大麦克风，或在任何地方按 **⌃⌥D**；也可以开「语音输入小条」。
3. 说一句、稍停一下：文字直接出现在光标处，中文句尾自动补「。」。

首页下半部分就是设置：说的语言、输入内容（原话 / 译成英文 / 译成中文）、停顿多久算一句、语音识别模型、中文转简体。改动自动保存。最近说过的话在首页最下面，没输入成功也能从那里复制。

第一次要开**辅助功能**（系统设置 → 隐私与安全性 → 辅助功能 → 打开「梅花转译」）。首页有提示条可以一键跳转，开了以后点「已允许，检查」。

详细用法（语音命令、悬浮小条、「…」菜单、剪贴板行为等）见下面的[语音输入悬浮窗](#语音输入悬浮窗)。

### 文字翻译

1. 把文字贴进左边的「原文」（或点「粘贴」）。
2. 按 ⌘↩ 或点「翻译」。译文逐字出现在右边。
3. 「译为」选「自动（中⇄英）」时，中文译成英文，其他语言译成中文；也可以指定目标语言。

![文字翻译](docs/screenshots/text-translate.png)

M1 Air 上一段 50 词的英文约 5 秒译完。

### 实时语音

1. 选「输入」设备（默认是系统输入；没有内置麦克风的 Mac 可以选外接话筒，或者选虚拟声卡来翻译会议、视频的声音）。
2. 点「开始」。每说完一句**稍停一下**，原文先出来，译文紧接着流式出现；每句下面的小字是耗时。
3. 「停顿多久算一句」：0.25–1.5 秒，默认 0.45 秒。越短越快，但说话中途的停顿可能把一句切成两半；说得慢就选 0.8 秒以上。
4. 「复制全部」「保存记录」可以把双语记录存成文本，存在 `~/Documents/梅花转译记录/`。

![实时语音](docs/screenshots/live-speech.png)

上图状态栏里的提示说明：这次内存不够同时放下 Qwen3-ASR 和翻译模型，所以自动改用了 Whisper（见[内存不够时](#内存不够时)）。

### 语音输入悬浮窗

打开 Pages、Word、备忘录、邮件或任何能打字的 App，再打开悬浮窗，对着话筒说话，文字直接出现在光标处。

![语音输入悬浮窗浮在 Pages 上](docs/screenshots/dictation-over-pages.png)

- **开始 / 停止**：点左边的麦克风，或在任何地方按 **⌃⌥D**。
- **先点一下要输入的文档**：悬浮窗不会抢焦点，标题里的「→ Pages文稿」就是文字要去的 App。
- 每说完一句、稍停一下，这句就识别并输入。中文句尾没有标点时自动补「。」，英文句子之间自动加空格。
- 悬浮窗总在最前面，所有桌面（Space）都显示；可以拖到任何位置，下次打开还在那里。外接显示器拔掉后，它会自动回到当前屏幕上。

**语音命令**（单独说一句，按拼音匹配，所以识别成同音字也能用）：

| 说 | 效果 |
|---|---|
| 换行 / 下一行 / new line | 换行（⇧↩：文档里是段内换行，聊天 App 里不会把消息发出去） |
| 另起一段 / 新段落 / new paragraph | 新段落（↩。注意：在多数聊天 App 里 ↩ 就是发送） |
| 撤销 / 撤回 / undo that | 撤销（⌘Z） |

**「…」菜单**里的设置：

![「…」菜单](docs/screenshots/dictation-menu.jpg)

| 设置 | 选项 |
|---|---|
| 说的语言 | 自动识别 / 中文 / 英文 |
| 输入内容 | 原话 / 译成英文 / 译成中文（译文用本机 Hy-MT3，会加载翻译模型） |
| 停顿多久算一句 | 同实时语音 |
| 中文转成简体 | 默认打开 |
| 语音识别模型 | 自动（优先 Qwen3-ASR）/ Qwen3-ASR（中文更准）/ Whisper（更省内存），下次开始时生效 |
| 复制刚才说的全部 | 没能输入时（比如焦点在悬浮窗自己身上），文字也记着，可以从这里复制 |

文字是用「剪贴板 + ⌘V」贴进去的，所以带不进格式，用的是文档光标处原来的样式。你原来剪贴板里的东西随后会放回去；临时内容带 `org.nspasteboard.TransientType` 标记，剪贴板管理工具会忽略它。

最前面如果是系统的密码或权限对话框（比如钥匙串询问），悬浮窗**不会**往里面输入或按键。

### 校对选中文字

在任何 App 里选中一段文字，点悬浮窗上的校对按钮（麦克风右边那个），或者用 URL 命令 `proofread/selection`。改动用红色（删去）和绿色（加入）标出来，确认后点「替换选中文字」。

![校对选中文字](docs/screenshots/proofread-selection.png)

- 替换前要保持原文仍然选中、焦点回到那个文档。
- 校对按钮是梅花色时表示校对模型已连上；灰色时把鼠标停在按钮上能看到原因。

### 文档校对

主窗口的「文档校对」标签。可以打开 txt、md、rtf、docx，校对结果可复制，或另存为 docx / txt。

![文档校对](docs/screenshots/proofread-tab.png)

**连接校对模型**：校对交给你自己局域网里的大模型，任何 OpenAI 兼容的服务都可以（llama.cpp 的 `llama-server`、LM Studio、Ollama 的 `/v1` 接口等）。

1. 「校对模型」填服务地址，比如 `http://192.168.1.20:8080`；有访问令牌就填在右边的密码框里（存在 macOS 钥匙串，不写进任何文件）。
2. 点「连接」，从下拉框里选模型。绿点和「已连接 · N 个模型」表示连上了。
3. **只允许本机和私网地址**（127.x、10.x、172.16–31.x、192.168.x、169.254.x、`.local`、IPv6 内网地址）。填外网地址会直接被拒绝，所以文字不会被发到外面。

校对的做法：长文按段落切成不超过 1200 字一块，逐块校对；模型如果把某块改写得太多（长度变化超过 ±30%），这块保留原文不动，免得把校对变成改写。

> 我们自己用的是一台 Windows 笔记本（RTX 3060 6 GB）上的 llama.cpp 网关：日常用 Qwen3.5-4B（一段约 7–8 秒），正式文件用 Qwen4-35B-A3B（约 25 秒）。网关只放行局域网网段、要求访问令牌，Windows 本机的程序不受影响。

### 本机模型

左侧「本机模型」页能看三个模型装没装、多大、是否已就绪；缺的可以点「下载缺失模型」。它和首次启动的模型准备是同一套下载器。

![本机模型](docs/screenshots/models.png)

第一次安装后打开 App，会看到：

![首次启动：准备本地模型](docs/screenshots/onboarding.png)

- 需要运行引擎 `llama.cpp`（≥ 1.2.0）和 `whisper-cpp`。源码安装的 `setup.sh` 会装好；安装包版会在模型准备页提示，装了 Homebrew 可以直接点「用 Homebrew 安装」。
- 模型下载到 `~/models`，逐个核对 SHA-256；下载中断后下次会从头下当前文件。
- 手工部署、模型 SHA 清单、`.pkg` 封装、Developer ID 签名和公证都写在 [`docs/本地模型部署与封装.md`](docs/本地模型部署与封装.md)。

### 内存不够时

16 GB 的 Mac 同时开着很多程序时，内存可能不够放下模型。梅花转译**加载模型前先看可用内存**，不够就不加载，避免整台 Mac 卡死（2026-12-19 真发生过一次：Q8 翻译模型加上另外十来个 Python 进程，把一台 16 GB 的 Mac mini 内存占满，只能强制重启）。


| 模型 | 加载前至少要有的可用内存 |
|---|---|
| 翻译 Hy-MT3-7B Q8 / Q4 | 10.5 GB / 6.5 GB（Q8 不够时自动改用 Q4） |
| 语音 Qwen3-ASR | 3.5 GB；实时语音还要再留出翻译模型那一份，不够就这一次改用 Whisper |
| 语音 Whisper | 1.5 GB |

关掉占内存的程序后点「重试」；确实要用可以点「仍然加载」，但有让整台 Mac 卡住的风险。「可用内存」= 总内存 −（App 内存 + 联动内存 + 被压缩的内存），和「活动监视器」里「已使用内存」的算法一致。

## 权限

| 权限 | 什么时候要 | 在哪里打开 |
|---|---|---|
| 麦克风 | 第一次点「开始」或语音输入时，系统会问 | 系统设置 → 隐私与安全性 → 麦克风 |
| 辅助功能 | 语音输入、校对选中文字（要往别的 App 里粘贴、复制） | 系统设置 → 隐私与安全性 → 辅助功能 → 打开「梅花转译」 |
| 钥匙串 | 读校对服务的访问令牌；**每次重新编译 App 后第一次会问一次**，输入登录密码点「始终允许」 | 弹窗 |

关于签名：macOS 按 App 的签名记住「辅助功能」授权。`app/build.sh` 用 `deploy/signing-cert.sh` 建的本机自签名证书「Plum Translate Local Signing」签名，所以重新编译后授权仍然有效；没有这个证书时退回临时签名（ad-hoc），每次编译后都要在「辅助功能」里删掉旧条目再重新添加。证书只在本机钥匙串里，不改系统信任设置。

## URL 命令

可以给「快捷指令」、Karabiner、脚本用（`-g` 表示不把 App 切到前面）：

```bash
open -g "plumtranslate://dictation/toggle"
```

| 命令 | 作用 |
|---|---|
| `dictation/start`、`dictation/stop`、`dictation/toggle` | 开始 / 停止语音输入（会顺便打开悬浮窗） |
| `panel/show`、`panel/hide`、`panel/toggle` | 显示 / 隐藏悬浮窗 |
| `proofread/selection` | 校对最前面 App 里选中的文字 |

## 隐私

- 翻译和语音识别都在本机进行：模型服务只监听 `127.0.0.1`，不开放给局域网。
- 校对只连本机或私网地址，外网地址在 App 里就被拒绝。访问令牌存在钥匙串里。
- 日志在 `~/Library/Logs/PlumTranslate/`，只记耗时和长度，不记你说的内容。打开 `defaults write local.plum.translate debugLog -bool true` 后，`segments.log` 会多记断句过程，同样不含内容。
- 只有你点「保存记录」时，双语记录才写到 `~/Documents/梅花转译记录/`。
- App 不联网检查更新，没有统计。

## 模型

| 用途 | 模型 | 许可 | 大小 | 说明 |
|---|---|---|---|---|
| 翻译 | [腾讯 Hy-MT3-7B](https://huggingface.co/tencent/Hy-MT3-7B-GGUF)（2026-11） | Apache-2.0 | Q8_0 8.7 GB / Q4_K_M 5.1 GB | 102 种语言；Q4 和原版只差 0.6 分以内 |
| 语音识别（默认） | [Qwen3-ASR-1.7B](https://huggingface.co/ggml-org/Qwen3-ASR-1.7B-GGUF) Q8_0（2026-01） | Apache-2.0 | 2.2 GB + 音频编码器 0.36 GB | 运行时约 3 GB 内存；需要 llama.cpp ≥ 1.2.0 |
| 语音识别（备用） | [Whisper large-v3-turbo](https://huggingface.co/ggerganov/whisper.cpp) q5_0 | MIT | 0.6 GB | 运行时约 0.8 GB 内存 |

为什么默认用 Qwen3-ASR：在 M1 Air 上用 132 段测试语音对比（`tests/asr-compare/`），中文字错率 **0.5%**，Whisper turbo 是 **18.4%**（多是同音字：「会议室」写成「会议式」、「之前」写成「追钱」）；英文两边都几乎全对。代价是每句慢约 0.25 秒（0.87 秒对 0.62 秒）、多占约 2 GB 内存。详见 [`tests/asr-compare/结果-2026-12-19.md`](tests/asr-compare/结果-2026-12-19.md) 和 [`docs/模型调研-2026-12.md`](docs/模型调研-2026-12.md)。

模型权重按各自的许可证使用，不受本项目许可证约束。

## 运行方式和资源占用

| 服务 | 程序 | 地址 | 什么时候启动 | 什么时候停 |
|---|---|---|---|---|
| 翻译 | `llama-server` + Hy-MT3 | `127.0.0.1:18080` | 第一次翻译时（或点「现在加载」） | 闲置 10 分钟，或退出 App |
| 语音识别 | `llama-server` + Qwen3-ASR | `127.0.0.1:18091` | 第一次点「开始」或开始语音输入时 | 同上 |
| 语音识别（备用） | `whisper-server` + Whisper | `127.0.0.1:18090` | 同上（选了 Whisper 或内存不够时） | 同上 |

- 闲置多久卸载可以改：`defaults write local.plum.translate idleMinutes 30`（分钟，0 表示不自动卸载）。
- 如果 `127.0.0.1:8081` 上已经有 `mt` 命令启动的翻译服务，App 直接借用它，退出时不关它。
- 退出时只结束自己启动的进程：残留的 `server.pid` 会先核对确实是 `llama-server` 才结束（电脑重启后这个 pid 可能已经属于别的程序）。
- 不开机自启，不常驻后台。

## 实时语音怎么做到快

2.2 及以前用 `whisper-stream`，每句话要等 4 秒多才出字。2.3 起 App 自己录音、自己断句，每句说完立刻交给常驻的识别服务，识别完马上流式翻译：

| 原因 | 现在的做法 |
|---|---|
| Whisper 每次都按 30 秒的窗口算，哪怕一句话只有 2 秒（M1 上约 4.2 秒） | 按句子长短选窗口（384 / 512 / 768 / 1500），短句约 0.6 秒；打开时先把这几档预热好。Qwen3-ASR 本来就按实际长度算 |
| 识别没把握时会升高“温度”重算好几遍，最坏 7–9 秒 | 关掉重算（`-nf`、`temperature_inc=0`） |
| 关掉时间戳（`-nt`）后，Whisper 的短句会无限重复（“Okay. Okay. Okay…”） | 保留时间戳；字数超过人能说的速度时换大一档窗口重认一次；连续重复的句子和短语会被合并 |
| 断句门槛太高，轻声的词被切掉 | 门槛降到 0.0025，并跟着环境噪音（最近 3 秒里最安静的五分之一）自动抬高；句尾判断也参考说话人自己的音量 |
| 静音时 Whisper 会编出句子（“Thank you.”、“谢谢观看”、`*music*`） | 过滤掉 |

实测（MacBook Air M1）：说完一句到出原文约 1–1.5 秒，译文第一个字约 1.5–2 秒，再加上「停顿多久算一句」的时间。

断句用 `tests/segmenter/run.sh` 核对过：背景声音在说话人音量的 10% 以内时句句都对；很响的背景人声（25%，像旁边开着电视）时，8 句里会有 1–3 句并在一起。

## 命令行工具

`cli/` 里是终端版本：`fy`（文字翻译、翻译剪贴板）、`fy-live`（实时语音翻译）、`zimu`（实时字幕）、`mt`（启停本机翻译服务）。用法见 [`cli/README.md`](cli/README.md)。

## 测试

| 脚本 | 测什么 |
|---|---|
| `tests/dictation/run.sh` | 语音输入：断句 → 识别 → 清理 → 会输入的文字。直接编译 App 自己的代码，不往任何地方输入。`ASR=whisper ./run.sh` 测 Whisper |
| `tests/asr-compare/run.sh` | Qwen3-ASR 和 Whisper 的错误率、速度、内存对比（`--quick` 只跑一小部分） |
| `tests/segmenter/run.sh` | 断句：8 句中英文，加不同音量的背景人声，检查每句是否被完整切出 |

App 的测试开关（用户默认设置 `local.plum.translate`，测完记得删掉）：

- `testWAV`：用一个 16 kHz 单声道 WAV 代替麦克风，按实时速度播放；
- `testFreeGB`：假装只有这么多可用内存，用来看内存不够时的提示；
- `debugLog`：在 `segments.log` 里记断句过程（只记长度）。

## 仓库结构

| 路径 | 内容 |
|---|---|
| `app/` | App 源码（SwiftUI）：`main.swift`（翻译、语音识别）、`Views.swift`（主窗口 / 首次模型页）、`Design.swift`（界面样式）、`ModelSetup.swift`（首次下载）、`Dictation.swift`（语音输入悬浮窗）、`Proofread.swift`（校对）；`build.sh` 编译安装 |
| `deploy/setup.sh` | 一键部署：装工具、下载并校验模型、建签名证书、编译安装 App |
| `deploy/signing-cert.sh` | 建本机代码签名证书 |
| `deploy/make-pkg.sh` | 打一个只装 App、首次打开自动下载模型的 `.pkg` |
| `cli/` | 终端命令 `fy`、`fy-live`、`zimu`、`mt` |
| `tests/` | 见[测试](#测试) |
| `docs/` | 截图、模型调研、`本地模型部署与封装.md` |
| `icons/original-B/` | 默认图标「水墨梅花 · 矢量原版」，含 SVG 原稿 |
| `icons/current-pixel-B/` | 备用图标「水墨梅花 · 像素 96 格」 |
| `icons/candidates/`、`icons/src/` | 设计过程中的其他方案，图标生成脚本 |

## 已知问题

- 识别再准也会有错字，尤其是人名、专有名词；重要文字发出去前看一眼，或者用「校对选中文字」过一遍。
- 背景里有人说话或开着电视时，别人的话也会被识别，句子也可能并在一起。尽量靠近麦克风，或者用耳麦。
- 实时语音在 16 GB 的 Mac 上常常放不下 Qwen3-ASR + 翻译模型，这时自动用 Whisper（状态栏会写明）。想强制用 Qwen3-ASR，在悬浮窗的「…」→「语音识别模型」里选它。
- 每次重新编译 App 后，第一次读校对令牌时钥匙串会问一次（钥匙串的「始终允许」按每次编译的程序记）。
- 改名并重新编译后，macOS 会把「梅花转译」当成新 App：麦克风、辅助功能、钥匙串授权可能要在系统设置里重新给一次（旧「梅花翻译」的条目可以删掉）。
- 2.4.0 留下的双语记录还在 `~/Documents/梅花翻译记录/`，2.5.0 起新记录写到 `~/Documents/梅花转译记录/`。
- Qwen3-ASR 把数字写成汉字（“十点”“百分之八”），Whisper 常写成阿拉伯数字。
- Hy-MT3 偶尔会用词偏差（例如把 485 visa 译成 work permit），专业文字建议人工过一眼。

版本记录见 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

[梅花转译 非商业源码共享许可 1.0](LICENSE)：可以自由使用、修改、分享，**不能用于商业目的**。模型权重和第三方程序（llama.cpp、whisper.cpp 等）按各自的许可证使用。
