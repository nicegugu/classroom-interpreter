# 课堂同传：离线实时转录 + 翻译

上课听英文讲座时，实时把老师的话转成英文字幕并翻译成中文，显示在一个始终置顶的悬浮窗里。
系统自带语音识别 + 本地 Ollama 大模型翻译，**全程离线**，录音和记录只保存在自己电脑上。
支持按课程加载术语表和"识别后纠错表"，专业术语越用越准。

## 环境要求

- Apple Silicon Mac，macOS 27 或更新（用到系统的 SpeechAnalyzer / SpeechTranscriber 端侧识别）
- Swift 命令行工具（`xcode-select --install`），不需要 Xcode
- [Ollama](https://ollama.com) 和一个本地模型，默认 `qwen2.5-coder:7b-instruct-q4_K_M`（`ollama pull qwen2.5-coder:7b-instruct-q4_K_M`；换模型用 `--model`）
- 只有第一次装 Ollama 模型、系统英文识别模型时需要联网

## App：课堂同传.app（菜单栏 + 悬浮窗）

```bash
scripts/build_app.sh        # 只需要命令行工具，生成 课堂同传.app
open 课堂同传.app
```

| 快捷键 | 作用 |
|---|---|
| ⌃⌥S | 开始录音 / 停止并保存 |
| ⌃⌥F | 显示 / 隐藏悬浮窗（隐藏后 App 在后台继续运行、继续录音） |
| ⌃⌥L | 锁定（鼠标穿透）/ 解锁 |
| ⌃⌥= / ⌃⌥- | 放大 / 缩小悬浮窗（底边不动） |

- 悬浮窗：双语卡片 / 字幕条 / 只显示中文；鼠标移上去出现工具栏；拖动移动，拖边缘改大小；始终置顶、所有桌面可见、不抢焦点
- 双语卡片和只显示中文可以滚动回看整节课；平时自动跟随最新一句，往上翻时停住并显示「回到最新」
- 工具栏（从左到右）：▶/■ 开始/停止 · 切换样式 · 字号小/大 · 英文原文开关 · 📖 术语表 · ⌨ 快捷键说明 · 🔓 锁定 · 👁 隐藏（后台继续运行，⌃⌥F 或再次打开 App 恢复）· ⏻ 退出（录音中要连点两次；先保存，再在访达里选中最新的双语记录）
- 识别引擎（菜单「识别引擎」，录音前切换）：
  - **系统识别**：macOS 端侧识别，最快（英文定稿约 0.8 秒），省电
  - **Whisper**：本机 whisper.cpp（`brew install whisper-cpp`，模型 `ggml-large-v3-turbo-q5_0.bin` 放在 `~/Library/Application Support/LectureFloat/models/`），更准（真实课堂专业术语 92% vs 57%），英文定稿约 1.7 秒，多占约 1GB 内存；只在录音时运行
- 音频来源（菜单「音频来源」）：麦克风（线下课，带自动增益）/ 电脑声音（网课、录播）
- 调整大小：拖右下角 ↘ 把手或窗口边缘、⌃⌥= / ⌃⌥-，或菜单「悬浮窗大小」里的预设（小 / 中 / 大 / 整屏宽字幕条）
- 术语表窗口（📖 或菜单「术语表管理」）：按课程查看术语表和纠错表、搜索、添加、删除、新建课程；**导入文件**支持 .txt / .csv / .tsv，每行「英文 + Tab 或逗号 + 中文」，只写英文表示保留英文，自动识别 UTF-8 / GBK（Excel 另存的 CSV）；同名术语会更新译法；改动从下次开始录音生效
- 菜单栏图标：样式、字号、背景不透明度、英文原文开关、共享屏幕时隐藏、课程术语表、打开记录
- 录音期间电脑不会自动睡眠（合上盖子仍会睡眠）
- 数据位置 `~/Library/Application Support/LectureFloat/`：`terms/`（术语表、纠错表，可直接编辑，加课程就放一对 `xxx.tsv` + `xxx.corrections.tsv` 到 `terms/glossaries/`）、`Records/`（每节课的 `.md` 双语记录、`.m4a` 录音、`.txt`、`.jsonl`）

代码结构：`Sources/LectureCore`（识别 → 纠错 → 断句 → 翻译，App 和命令行共用）、`Sources/LectureFloat`（App）、`Sources/LectureProbe`（命令行测试工具）。

# 命令行测试工具 LectureProbe

## 麦克风实时测试（真实课堂）

```bash
./live.sh            # 开始录音 + 实时识别 + 翻译，Ctrl-C 结束；也可以双击「开始录音.command」
./live.sh --vp       # 打开系统降噪/回声消除再试
```

按课程加载术语表和纠错表（逗号分隔，通用表 + 课程表叠加）：

```bash
./live.sh --glossary glossary.tsv,glossaries/graph.tsv --corrections corrections.tsv,glossaries/graph.corrections.tsv
```

结束后在 `out/` 里生成：`live_时间.md`（双语记录）、`live_时间.m4a`（录音，可用 `run` 重放分析）、`.txt` / `.jsonl`。

## 运行

```bash
swift build -c release                       # 只需要命令行工具，不需要 Xcode
scripts/make_audio.sh                        # 用 say 生成测试讲课音频（Samantha 美音 / Daniel 英音）
.build/release/LectureProbe check            # 查看系统识别模型状态
.build/release/LectureProbe run test/lecture_samantha.wav --translate --fast   # 按真实语速跑完整链路
python3 scripts/score.py test/lecture_ref.txt glossary.tsv out/<tag>.txt      # 计算词错率和术语命中率
```

常用参数：`--engine dictation`（旧版识别器）、`--no-context`（不传术语提示）、`--no-correct`（不做识别后纠错）、
`--no-realtime`（不按语速，直接跑完）、`--model <ollama 模型名>`。

## 文件

| 文件 | 作用 |
|---|---|
| `glossary.tsv` | AI 术语表：英文 → 中文译法，`=` 表示保留英文 |
| `corrections.tsv` | 识别后纠错表：正则 → 替换；第三列写 `hint` 的只提示给翻译模型，不直接改原文 |
| `Sources/LectureProbe/main.swift` | 识别、纠错、断句、翻译整条链路 |
| `out/*.jsonl` | 每次运行的事件日志（临时字 / 定稿 / 句子 / 译文，带时间） |
