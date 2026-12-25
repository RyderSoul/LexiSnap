# AGENTS.md — LexiSnap 开发协作规范

## 项目定位

`LexiSnap` 采用 **Rust Core (`core/`) + macOS 原生 Swift 壳 (`Sources/`)** 架构，保持**零 WebView、极低内存、毫秒级离线查词、跨端共享核心**的工程原则。

## 目录与分层边界

- `core/`：跨平台 Rust 核心引擎（ECDICT、词形还原、`VOCAB.md` 读写闭环、双层路由、AI Prompt 与 SSE 协议、配置与查词统计、C-FFI）。**严禁引入 macOS 专属 API**，保持能在 macOS / Windows / Linux / 移动端编译。
- `Sources/CLexiSnapCore/`：C-FFI 头文件与 Swift `module.modulemap`。
- `Sources/LexiSnapBridge/`：Swift 6 对 C-FFI 的类型安全封装与 `URLSession` SSE 流式驱动（不引入 AppKit/SwiftUI）。
- `Sources/LexiSnapApp/`：macOS 原生桌面层（`NSPanel`、菜单栏、热键、AX/剪贴板取词、Vision OCR、AVSpeech、SwiftUI 视图）。
- `Tests/LexiSnapTests/`：Swift ↔ Rust FFI 端到端集成测试。
- `scripts/`：`build_ecdict.py`（词典构建）与 `build_app.sh`（一键编译 Rust + Swift 并组装 `.app`）。

## 安全边界（必须遵守）

1. **严禁污染真实个人词库**：测试、脚本或调试过程中**绝对不能修改**用户真实的 `~/Documents/english_coach/VOCAB.md`；所有 `VOCAB.md` 写入测试必须在临时目录副本上进行。
2. **严禁提交密钥与超大词库**：API Key 只保存在本机配置中；不要把完整 `stardict.db` 或 `ecdict.csv` 提交到仓库（仅保留轻量 `Resources/sample_ecdict.sqlite`）。
3. **系统目录与 Git 操作**：未经明确确认，不要执行 `git push`，也不要写入 `/Applications`。

## 常用验证命令

```bash
# 1. 运行 Rust 核心单元测试
cargo test --manifest-path core/Cargo.toml

# 2. 构建 Rust Release 静态库
cargo build --release --manifest-path core/Cargo.toml

# 3. 运行 Swift FFI 集成测试
swift test

# 4. 生成或重建内置精简示例词典
python3 scripts/build_ecdict.py --sample --output Resources/sample_ecdict.sqlite

# 5. 一键编译并组装 build/LexiSnap.app
./scripts/build_app.sh
```

## 编码约定

- Rust FFI 层必须保证所有 C 字符串分配都可通过 `lexisnap_string_free` 安全释放，严禁 panic 跨 FFI 边界（使用 `catch_unwind` 防护）。
- Swift 侧遵循 Swift 6 严格并发安全（显式 `Sendable`、`@MainActor` 标注）。
- `VOCAB.md` 写入操作必须保持幂等去重、单元格转义、原子写入，且绝不改动目标表格之外的任何文本。
