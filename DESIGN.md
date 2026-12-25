# LexiSnap 架构设计文档（DESIGN）

## 1. 架构选型：Rust Core + 各端原生壳

为了同时达成 **极致轻量（零 WebView）+ 毫秒响应 + 真正多端可维护（macOS / Windows / Linux / iOS / Android）**，LexiSnap 采用 **共享 Rust 核心引擎 + 原生平台壳** 分层架构：

```text
┌────────────────────────────────────────────────────────────────────┐
│  Platform Shells (零 WebView，按平台使用最佳原生 UI 与系统能力)         │
│  ┌──────────────────────────────┐  ┌────────────────────────────┐ │
│  │ macOS (已实现)                │  │ Windows / Linux / Mobile   │ │
│  │ SwiftUI + AppKit + NSPanel   │  │ (未来复用同一 Rust Core)    │ │
│  │ Vision OCR / AVSpeech / AX   │  │ WinUI / GTK / Swift / JNI  │ │
│  │ URLSession (原生代理/TLS)     │  │                            │ │
│  └──────────────┬───────────────┘  └─────────────┬──────────────┘ │
└─────────────────┼────────────────────────────────┼────────────────┘
                  │ C-ABI 静态库 (liblexisnap_core.a + JSON payload)
┌─────────────────▼────────────────────────────────▼────────────────┐
│  core/ : lexisnap-core (Pure Rust, 极简依赖, 跨平台 100% 共享)       │
│  ├── ecdict.rs + lemmatizer.rs   : SQLite <5ms 离线词典与词形还原    │
│  ├── vocab.rs                    : VOCAB.md 解析、缓存与安全原子写入  │
│  ├── router.rs                   : 智能双层路由（词/短语 vs 句/报错）  │
│  ├── ai.rs                       : Prompt 构造、请求组装、增量 SSE   │
│  ├── settings.rs + history.rs    : 配置持久化与本地查词频次统计       │
│  ├── engine.rs + ffi.rs          : 统一引擎编排与无泄漏 C-FFI 导出   │
│  └── bin/lexisnap-cli.rs         : 跨平台 CLI 工具                  │
└───────────────────────────────────────────────────────────────────┘
```

### 为什么网络传输放在原生壳、协议解析放在 Rust Core？
- macOS 用户常使用系统代理 / Surge / PAC / 企业根证书。让 Swift 的 `URLSession.bytes` 负责 TLS 与代理连接，可零配置完全兼容系统网络环境；
- 同时把 **URL 规整、Prompt 生成、JSON 请求构造、增量 SSE 帧解析与错误提取** 全部留在 Rust Core，既避免了引入重型异步运行时（tokio/hyper/rustls 带来的体积和编译开销），又保证所有平台的协议行为 100% 一致。

---

## 2. 核心模块说明

### 2.1 Rust Core (`core/src/`)
- **`lemmatizer.rs`**：
  - 规则还原（复数 `-s/-es/-ies`、过去式/分词 `-ed/-ied/-d`、进行时 `-ing`、双写辅音如 `running→run`/`adopted→adopt`、副词 `-ly/-ily` 如 `efficiently→efficient`、`compatibly→compatible`、比较级 `-er/-est`）。
  - 常见不规则变形映射表（`went→go`、`better→good`、`children→child`、`took→take` 等）。
  - ECDICT `exchange` 字段解析（`p:` 过去式、`d:` 过去分词、`i:` 现在分词、`3:` 第三人称单数、`s:` 复数、`0:` 原形指向）。
- **`ecdict.rs`**：
  - 直接兼容官方 ECDICT `stardict` SQLite 表结构，英译中使用 `COLLATE NOCASE` 索引亚毫秒命中。
  - 若命中词条在 `exchange` 中指向 `0:<lemma>`，自动加载原形词条以补全核心释义与考纲标签，并将原形传给 `VocabService` 联动排雷。
  - **离线中译英反查**：首次中文查词时按需在内存中建立核心高频词反向索引（牛津 3000 / 柯林斯 / 考纲 / 前 25,000 高频词，仅占数 MB 内存），热查耗时 < 2ms；按精确词义边界、词频与原形优先级排序，生僻词自动回退有界 SQLite 查询。
- **`vocab.rs`**：
  - 按标题关键字识别 `形近词排雷对照表`、`分层追踪词库`（①～④）、`待消化生词池`。
  - 支持斜杠复合词条拆索引（如 `` `affect / effect` `` 拆成 `affect` 与 `effect`）。
  - 支持 `### ④ 拼写熟练` 的标准表格与引用块行内反引号词表（`` > `want`、`need`、... ``）。
  - 基于文件 `mtime` 缓存，自动感知外部私教更新；文件不存在时优雅降级不报错。
  - `append_to_inbox` 仅在 `## 待消化生词池` 表格最后一行之后插入单行，自动去重、清洗 `|` 与换行符，临时文件 + 原子替换写回，绝不触碰文件其余任何字节。
- **`router.rs`**：
  - 识别英文单词 / 1～3 词短语 → `LocalThenAI`（本地毫秒首屏 + AI 流式词典精解）。
  - 识别 1～6 字中文短词 → `LocalThenAI`（本地离线中译英高频候选词 + AI 汉英词典精解）。
  - 识别技术报错 / 堆栈 / 代码片段 → `AIDirect(ExplainError)`。
  - 识别中文长句 / 段落 → `AIDirect(Translate)`（中译地道英文）。
  - 识别英文长句 / 段落 → `AIDirect(Translate)`（可一键切句法拆解 / 润色 / 总结）。
- **`ai.rs`**：
  - `PromptBuilder`：内置"零晦涩语法术语的大白话解释"、"精准自然翻译"、"地道外企/口语润色"、"技术报错直译与排查建议"提示词，支持用户自定义系统 Prompt。
  - `SseParser`：状态机按行缓冲解析 `data: {...}` 与 `data: [DONE]`，支持跨分片 UTF-8 / 半行切分、兼容 `delta.content` 与部分模型 `delta.reasoning_content`、兼容非流式 JSON 错误体。
- **`ffi.rs` & `core/include/lexisnap_core.h`**：
  - Opaque handle (`LexiSnapEngineHandle`、`LexiSnapSseParserHandle`) + JSON UTF-8 C 字符串返回 + 统一 `lexisnap_string_free`，内存归属清晰，Swift/C#/Kotlin/Python 均可直接绑定。

### 2.2 macOS 原生壳 (`Sources/`)
- **`CLexiSnapCore`**：SwiftPM C module target 暴露 `lexisnap_core.h`。
- **`LexiSnapBridge`**：Swift 6 强类型 `Sendable` 封装层，隐藏所有裸指针与 C 字符串释放细节，并提供基于 `URLSession.bytes` + Rust `SseParser` 的 `AsyncThrowingStream` 流式接口。
- **`LexiSnapApp`**：
  - `FloatingPanel`：`.nonactivatingPanel` + `.floating` + 多屏边界修正 + 置顶图钉 + `Esc` 关闭 + 外部点击自动收起。
  - `HotKeyManager`：Carbon `RegisterEventHotKey` 全局热键（无需额外输入监控权限）。
  - `SelectionCaptureService`：AXUIElement 优先取词 + 剪贴板全类型快照备份 → `⌘C` → 恢复剪贴板。
  - `OCRService`：`screencapture -i -s -x` + Vision `VNRecognizeTextRequest` 离线中英识别。
  - `SpeechService`：`AVSpeechSynthesizer` 美式/英式发音。

---

## 3. 安全边界

- 所有测试必须在临时目录副本上验证 `VOCAB.md` 写入，绝不修改用户真实的个人词库文件（如 `~/Documents/english_coach/VOCAB.md`）。
- 不在仓库保存 API Key 或完整 ECDICT 大库；不未经确认 `git push` 或修改 `/Applications`。
