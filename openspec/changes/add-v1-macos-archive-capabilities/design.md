## Context
V1 目标是在 macOS 12+ 提供 ZIP/7z 压缩解压、分卷、密码、菜单栏与 Finder 集成，并保证跨平台（尤其 Windows）解压体验干净可用。当前仓库无既有实现和规格，需先定义可执行的架构边界与能力拆分。

## Goals / Non-Goals
- Goals:
  - 提供统一的压缩引擎抽象，避免 UI 与 `7zz` 命令细节耦合。
  - 建立任务中心，统一状态管理、取消重试、日志和错误码。
  - 支持三种入口（主窗口、菜单栏、Finder）共享同一任务执行管道。
  - 默认开启 Windows 兼容净化，并可由用户显式关闭。
- Non-Goals:
  - 云同步、账号体系、在线分享。
  - RAR 写入和压缩包内容编辑。

## Decisions
- Decision: 使用 `7zz` 作为统一底层引擎。
  - Why: 一套能力即可覆盖 ZIP/7z、分卷、加密和跨平台行为，减少多引擎差异。
  - Alternative considered: 组合系统 `Archive Utility` 与第三方库。被拒绝，因分卷与加密能力不完整且元数据净化不可控。

- Decision: 建立 `ArchiveService -> TaskOrchestrator -> UI Entry` 的三层结构。
  - Why: 命令执行、任务生命周期和界面入口解耦，便于扩展 Finder/Menu Bar。
  - Alternative considered: 各入口直接调用 `Process`。被拒绝，因状态与错误处理会重复且难以测试。

- Decision: 任务数据默认使用 SQLite 持久化。
  - Why: 支持最近任务、状态筛选、日志检索，且比 JSON 更适合并发更新。
  - Alternative considered: JSON 文件。被拒绝，因并发写入与查询性能风险更高。

- Decision: Finder 扩展通过 App Group + XPC 投递任务。
  - Why: 符合 macOS 扩展隔离模型，支持可靠通信和状态回传。
  - Alternative considered: URL Scheme 单向唤起。被拒绝，因无法稳定回传任务状态。

- Decision: Windows 兼容净化在压缩阶段通过显式排除规则实现（默认开启）。
  - Why: 直接满足 PRD 对 `__MACOSX/`、`.DS_Store`、`._*` 的排除要求。
  - Alternative considered: 事后删除压缩包内条目。被拒绝，因实现复杂且风险更高。

## Risks / Trade-offs
- 分卷命名兼容风险：不同解压工具对命名规则容忍度不同。
  - Mitigation: 固定命名策略并建立跨工具回归矩阵。

- Finder 与主程序通信中断风险：可能导致右键任务丢失。
  - Mitigation: 增加投递确认、失败重试和跳转主窗口降级路径。

- 大文件任务中断后残留风险：可能产生半成品文件。
  - Mitigation: 任务结束清理策略 + 失败提示引导用户重试。

## Migration Plan
1. 先落地引擎适配与任务状态机，完成 CLI 层可验证能力。
2. 再接入主窗口与菜单栏，验证核心用户流程。
3. 最后接入 Finder 扩展通信，联调任务追踪。
4. 完成 Windows 兼容回归和 KPI 统计后进入发布准备。

## Open Questions
- 自定义分卷大小的输入上限是否需要产品层限制（PRD 只给出最小值 `1MB`）。
- 输出冲突策略的默认值（跳过/覆盖/重命名）需在交互稿中最终确认。
- 通知中心消息模板（成功/失败）是否需要多语言支持。
