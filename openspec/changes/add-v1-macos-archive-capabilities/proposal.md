# Change: Add V1 macOS Archive Capabilities

## Why
当前仓库尚无实现规格，但 `PRD.md` 已定义了 V1 的核心功能、质量目标和里程碑。需要先将 PRD 转化为可验证的 OpenSpec 变更提案，作为后续实现和测试的统一基线。

## What Changes
- 新增 `archive-engine` 能力规格，覆盖 ZIP/7z 压缩解压、分卷、密码与错误码语义。
- 新增 `task-orchestration` 能力规格，覆盖任务状态机、取消/重试、失败隔离、日志与可观测性。
- 新增 `desktop-entrypoints` 能力规格，覆盖主窗口、菜单栏入口、Finder 右键触发与设置页。
- 新增 `windows-compatibility` 能力规格，覆盖默认开启的 Windows 兼容净化规则与开关行为。
- 形成分阶段任务清单，按“底层引擎 -> 任务系统 -> 入口集成 -> 质量验收”推进。

## Impact
- Affected specs:
  - `archive-engine`
  - `task-orchestration`
  - `desktop-entrypoints`
  - `windows-compatibility`
- Affected code (planned):
  - `App` (SwiftUI 主窗口、设置、任务列表)
  - `Menu Bar` (快捷入口与最近任务)
  - `Finder Extension + XPC/App Group` (右键触发与回传)
  - `7zz Adapter` (`Process` 执行、进度解析、错误码映射)
  - `Local Store` (任务与日志持久化)

## Gaps / Clarifications to Confirm During Implementation
- 任务数据持久化在 PRD 中给出 “SQLite 或 JSON” 两种方案；本提案默认采用 SQLite，以支持任务检索和近期任务展示。
- 分卷命名兼容细节（不同工具对扩展名规则的严格程度）在实现阶段需通过跨工具回归验证固化。
- Finder 扩展通信失败后的降级交互文案与重试策略需要在 UI 设计阶段最终确认。
