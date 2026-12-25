# LexiSnap

**极速、轻量、零 WebView 的跨平台原生中英双向划词词典与 AI 流式翻译工具（支持 macOS / iOS / Windows）。**

采用 **跨平台 Rust 核心引擎（`core/`） + 各端纯原生壳（macOS SwiftUI/AppKit · iOS SwiftUI · Windows WPF）** 架构：彻底告别 Electron / WebView 内存占用与冷启动卡顿，离线查词耗时 **< 5ms**，三端共用同一套 Rust 核心引擎与 77 万词 ECDICT 离线词库。

---

## 核心特性

### 1. 离线 ECDICT 中英双向词典（< 5ms 秒出）
- **英译中秒出**：直连标准 ECDICT `stardict.db`（支持完整 77 万词条），B-Tree 索引亚毫秒响应。
- **离线中译英反查**：输入 1～6 字中文词组（如「采纳」「终端」「高效」「电池续航」），基于内存核心词索引毫秒级反查高频地道英文候选词，按牛津 3000 / 柯林斯 / 词频 / 精确词义排序，支持点击词条直接深查或一键朗读。
- **自动词形还原**：自动识别过去式、分词、复数、副词与不规则变形（如 `adopted -> adopt`、`efficiently -> efficient`、`children -> child`、`went -> go`）。
- **核心考纲与词频标签**：展示音标、核心中文释义、牛津 3000、柯林斯星级、四六级 / 考研 / 雅思 / 托福 / GRE 与词频排名。
- **原生离线发音**：内置 macOS `AVSpeechSynthesizer` 美式 / 英式发音；中译英场景自动朗读对应英文表达。

### 2. 原生悬浮窗 + 全局自定义快捷键
- **非激活 `NSPanel` 悬浮窗**：弹出不抢当前应用焦点，跟随光标位置弹出并自动避让多屏边缘，支持顶部/底部拖动、置顶图钉（`⌘P`）、`Esc` / `⌘W` 快速关闭、开机自启动。
- **无侵入划词取词**：优先通过 macOS 辅助功能（Accessibility API）直接读取选区；不可用时安全回退模拟 `⌘C` 并在取词后自动还原原剪贴板（自动避开密码输入框，防止剪贴板竞争覆盖）。
- **自由选中与复制**：AI 区域采用原生 `NSTextView` 渲染 Markdown，支持跨行划选、双击选词、右键复制与 `⌘C` / `⇧⌘C`。

### 3. 智能双层路由 + AI 流式精解与翻译
- **全兼容 OpenAI 协议网关**：支持自定义 Base URL、API Key（本地 Ollama / vLLM 等可留空）、Model 与附加 Prompt，**支持一键探测上游 `/v1/models` 并下拉选择模型**。
- **智能双层路由**：
  - **英文单词/短语 & 中文短词**：本地 ECDICT **零延迟秒出**，AI 异步流式补充双向专业词典精解（音标、义项、常见搭配、双语例句、词源与近义辨析）。
  - **长句 / 段落**：直连 AI 流式翻译，一键切换「词典精解 / 翻译 / 润色 / 总结 / 句法拆解 / 代码报错」六种内置模式。
  - **报错日志 / 堆栈 / 代码片段**：自动识别并切入「代码/报错」模式，直给错误本质、常见原因与排查建议。
- **安全与隐私边界**：切换网关域名时自动清空旧 API Key 草稿；连接测试使用临时草稿不覆盖已保存配置；配置文件以 `0600` 权限落盘。

### 4. 离线区域截图 OCR
- 默认快捷键 `⌥⇧O` 唤起系统区域截屏，使用 macOS 原生 `Vision` 框架离线识别中英文文字。
- **默认纯本地识别不自动上传云端**，可在偏好设置中按需开启「OCR 识别后自动发送给 AI」。

### 5. 可选 Markdown 个人词库闭环（`VOCAB.md`）
- 支持关联个人 Markdown 词库文件（路径可在偏好设置中自定义，未配置或文件不存在时自动优雅降级）。
- 只读解析「形近词排雷对照表」与「分层追踪词库（①～④ 档）」，命中形近词时在浮窗顶部高亮排雷提醒，命中已追踪词时展示熟练度徽章与累计查词次数。
- 支持按 `⌘S` / `⌥S` 一键安全追加到「待消化生词池」表格末尾（幂等去重、原子写回，绝不改动表格之外的任何内容）。

---

## 安装与使用

前往本仓库 [Releases](https://github.com/RyderSoul/LexiSnap/releases) 页面下载对应平台的预编译包（每个安装包均附带 `.sha256` 校验文件）：

### macOS（Apple Silicon / arm64）

1. 下载 `LexiSnap-vX.Y.Z-macos-arm64.zip` 并解压，将 `LexiSnap.app` 拖入 `/Applications`。
2. 首次运行前移除未公证应用的隔离属性：

```bash
xattr -cr /Applications/LexiSnap.app
open /Applications/LexiSnap.app
```

> **软件内更新**：菜单栏点击「检查更新 (GitHub)...」或在「偏好设置 → 快捷键与权限」中可自动检测新版、校验 SHA-256 并原地原子替换重启。

### iOS（单证书侧载版 / iOS 17+）

1. 下载 `LexiSnap-vX.Y.Z-ios-unsigned.ipa`（单 Target、零 App Extension，单证书 P12 / AltStore / SideStore / Sideloadly 可直接重签安装）。
2. 核心功能与桌面端一致：中英双向离线词典、AI 6 模式流式精解、上游模型自动探测、拍照/相册离线 Vision OCR、原生美/英发音。
3. **快捷指令一键截屏翻译**：内置原生 App Intents（「用 LexiSnap 查词」「用 LexiSnap 离线 OCR」），可在 iOS「快捷指令」中绑定到操作按钮或轻点背面两下，实现「截屏 → 自动离线 OCR 翻译」。
4. 在 App「设置」页通过系统「文件」App（支持 iCloud Drive）即可导入完整 `stardict.db` 与个人 `VOCAB.md`。

### Windows（x64 / Windows 10 2004+ / Windows 11）

1. 下载 `LexiSnap-vX.Y.Z-windows-x64.zip` 解压到任意目录，双击 `LexiSnap.exe` 运行（纯原生 WPF + 静态链接 CRT 的 `lexisnap_core.dll`，零 WebView，无需额外安装 VC++ 运行时）。
2. 默认全局快捷键：`Alt+D` 划词查词 / 翻译、`Alt+Shift+L` 唤起浮窗、`Alt+Shift+O` 区域截图离线 OCR。
3. 完整 77 万 `stardict.db` 可直接放入 `%APPDATA%\LexiSnap\stardict.db` 或在设置页手动选择路径。

### 导入完整版 ECDICT 77 万词离线词库（三端通用，强烈推荐）

安装包已内置开箱即用的 92 词精简示例库。如需完整的 **770,611 词条** 离线中英双向词典，推荐直接下载预构建好的 SQLite 词库包（基于开源 [skywind3000/ECDICT](https://github.com/skywind3000/ECDICT)，MIT 协议）：

- **直接下载（约 46 MB，解压后 114 MB `stardict.db`）**：
  - [LexiSnap-ECDICT-770k-stardict.zip](https://github.com/RyderSoul/LexiSnap/releases/download/dict-ecdict-770k/LexiSnap-ECDICT-770k-stardict.zip)（[SHA-256 校验文件](https://github.com/RyderSoul/LexiSnap/releases/download/dict-ecdict-770k/LexiSnap-ECDICT-770k-stardict.zip.sha256)）
- **导入方式**：
  - **macOS**：解压得到 `stardict.db`，放入 `~/Library/Application Support/LexiSnap/stardict.db`（或在「偏好设置 → 离线词典」选择路径）。
  - **iOS**：解压得到 `stardict.db`（可存入「文件」/ iCloud Drive），在 App「设置 → 离线词典 → 导入」中选择即可。
  - **Windows**：解压得到 `stardict.db`，放入 `%APPDATA%\LexiSnap\stardict.db`（或在设置页选择路径）。

也可以随时通过仓库脚本自行从上游 CSV 构建：

```bash
# 自动下载官方 skywind3000/ECDICT 数据并构建带索引的 SQLite 词库
python3 scripts/build_ecdict.py --download --output ~/Library/Application\ Support/LexiSnap/stardict.db

# 或将本地已有的 ecdict.csv 转换为 SQLite 词库
python3 scripts/build_ecdict.py --csv /path/to/ecdict.csv --output ~/Library/Application\ Support/LexiSnap/stardict.db
```

### 方式三：配置 AI 网关

1. 打开 **偏好设置 (`⌘,`) → AI 网关**。
2. 填入 OpenAI 兼容网关的 `Base URL`（填根域名或带 `/v1` 均可，如 `https://api.openai.com/v1`、`http://localhost:11434`）与 `API Key`。
3. 点击模型输入框右侧的 **「获取模型」** 自动拉取上游模型列表并下拉选择，或手动填写模型名。
4. 点击 **「测试连接」** 验证通过后，点击 **「保存 AI 设置」**。

---

## 权限说明与更新不掉权限建议

LexiSnap 仅在对应功能需要时请求以下两项 macOS 权限：

| 权限 | 用途 | 路径 |
| --- | --- | --- |
| **辅助功能（Accessibility）** | 全局划词自动读取选中文字 | 系统设置 → 隐私与安全性 → 辅助功能 |
| **屏幕录制（Screen Recording）** | 区域截图离线 OCR（不使用 OCR 可不授予） | 系统设置 → 隐私与安全性 → 录屏与系统录音 |

### 关于「更新后权限失效 / 已勾选仍显示未授权」
- **授权后需重启**：macOS 屏幕录制权限状态按进程缓存，勾选后请点击偏好设置里的 **「重启 LexiSnap 使权限生效」**。
- **临时签名（ad-hoc）覆盖更新**：未配置固定代码签名证书时，每次重新编译或下载新版本都会改变二进制签名哈希（CDHash）。此时系统设置里的开关可能看起来仍是打开状态，但底层绑定的是旧版哈希，需要选中 `LexiSnap` 点击左下角 **`-` 号彻底删除后重新添加** 并重启应用。
- **自行编译如何永久避免反复授权**：在 macOS「钥匙串访问」中创建一个本地自签「代码签名」证书（例如命名为 `LexiSnap Local Sign`），后续执行 `./scripts/build_app.sh` 时脚本会自动检测并使用该证书签名（也可显式指定 `CODESIGN_IDENTITY="证书名" ./scripts/build_app.sh`），此后覆盖更新将保留所有 TCC 授权。

---

## 快捷键一览

### 全局快捷键（均可在偏好设置中自定义录制）

| 默认快捷键 | 功能 |
| --- | --- |
| `⌥D` | 划词查词 / 翻译（无选区时打开浮窗） |
| `⌥⇧O` | 区域截图离线 OCR |
| `⌥⇧L` | 唤起浮窗并聚焦搜索框 |

### 浮窗与窗口内快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌘W` / `Esc` | 关闭当前窗口 / 隐藏浮窗 |
| `⌘L` / `⌘F` | 聚焦搜索框并全选 |
| `⌘1` ～ `⌘6` | 切换 AI 模式（词典精解 / 翻译 / 润色 / 总结 / 句法拆解 / 代码报错） |
| `⌘R` | 重新生成 AI 结果 |
| `⌘P` | 固定 / 取消置顶浮窗 |
| `⌘C` / `⇧⌘C` | 复制选中文字 / 复制完整结果 |
| `⌘E` | 朗读当前词或对应英文译文 |
| `⌘S` / `⌥S` | 一键加入个人生词池 |
| `⌘,` | 打开偏好设置 |

---

## 从源码构建

### 环境要求
- macOS 14.0+（Apple Silicon 或 Intel）
- Xcode Command Line Tools（Swift 6+）
- Rust 工具链（`cargo` / `rustc`）

### 构建与测试

```bash
# 1. 运行 Rust 核心单元测试
cargo test --manifest-path core/Cargo.toml

# 2. 编译 Rust 静态库并运行 Swift ↔ Rust FFI 集成测试
cargo build --release --manifest-path core/Cargo.toml
swift test

# 3. 一键构建并打包 build/LexiSnap.app（含静态链接校验与自检）
./scripts/build_app.sh

# 4. 构建 iOS 未签名 .ipa（需 Xcode + rustup target add aarch64-apple-ios）
./scripts/build_ios_ipa.sh

# 5. Windows 端构建（在 Windows x64 上执行）
# $env:RUSTFLAGS="-C target-feature=+crt-static"
# cargo build --release --manifest-path core/Cargo.toml
# dotnet publish windows/LexiSnap.Windows/LexiSnap.Windows.csproj -c Release -r win-x64 --self-contained true

# 运行 macOS 打包产物
open build/LexiSnap.app
```

---

## 项目架构

```text
LexiSnap/
├── core/                      # 跨平台纯 Rust 核心引擎（无 macOS 专属依赖）
│   ├── include/lexisnap_core.h
│   └── src/
│       ├── ecdict.rs          # ECDICT SQLite 离线英汉查询 + 内存核心词汉英反查
│       ├── lemmatizer.rs      # 词形还原与不规则变形表
│       ├── router.rs          # 中英双向智能双层路由
│       ├── ai.rs              # 双向 Prompt 构造、请求组装、UTF-8 安全增量 SSE 解析器
│       ├── vocab.rs           # 可选 VOCAB.md 解析、mtime 缓存与字节偏移安全原子写入
│       ├── settings.rs        # 配置持久化（0600）与查词历史统计
│       ├── engine.rs / ffi.rs # 核心编排与防 panic C-ABI 导出
│       └── bin/lexisnap-cli.rs
├── Sources/
│   ├── CLexiSnapCore/         # C-FFI Swift modulemap 桥接层
│   ├── LexiSnapBridge/        # Swift 6 类型安全封装 + URLSession SSE 流式与模型探测（macOS / iOS 共享）
│   └── LexiSnapApp/           # macOS 原生层（NSPanel、菜单栏、热键、取词、Vision OCR、发音、应用内更新）
├── ios/                       # iOS 原生 SwiftUI 单 Target 工程（XCFramework、Vision OCR、App Intents）
├── windows/                   # Windows 原生 .NET 8 WPF 工程（P/Invoke、UIA、WinRT OCR、系统托盘）
├── .github/workflows/         # GitHub Actions 三端 CI 与自动发版工作流
├── Tests/LexiSnapTests/       # Swift ↔ Rust FFI 集成测试
├── Resources/                 # Info.plist、应用图标、内置精简示例词库
└── scripts/
    ├── build_ecdict.py        # 示例库生成 & 完整 ECDICT 下载转换脚本
    ├── build_app.sh           # 一键编译、签名、校验并组装 macOS .app
    └── build_ios_ipa.sh       # 一键编译 Rust XCFramework 并打包未签名 iOS .ipa
```

更多架构细节见 [DESIGN.md](DESIGN.md)。

---

## 致谢与许可

- 离线词典格式兼容开源项目 [skywind3000/ECDICT](https://github.com/skywind3000/ECDICT)。
- 本项目采用 [MIT License](LICENSE) 开源。
