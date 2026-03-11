## 1. Foundations
- [x] 1.1 固化 `7zz` 适配层接口（压缩、解压、分卷、密码、进度、退出码）并补充命令构造单测。
- [x] 1.2 定义统一错误码映射（`E1001`~`E1008`）与用户可读错误信息。
- [x] 1.3 建立任务实体与状态机（等待/进行中/成功/失败/取消）及状态迁移规则。

## 2. Core Archive Flows
- [x] 2.1 实现 ZIP/7z 压缩流程（单文件、多文件、目录；输出路径与名称）。
- [x] 2.2 实现 ZIP/7z 解压流程（目标目录 + 冲突策略：跳过/覆盖/重命名）。
- [x] 2.3 实现分卷压缩（`100MB`/`500MB`/`1GB` + 自定义最小 `1MB`）与分卷命名校验。
- [x] 2.4 实现分卷自动识别解压与缺卷检测，缺卷时阻断输出并提示缺失卷名。
- [x] 2.5 实现密码压缩与密码解压（错误密码重试，错误时不产出无效文件）。

## 3. Task UX and Reliability
- [x] 3.1 主窗口接入拖拽选择、参数编辑、进度显示、取消、失败重试。
- [x] 3.2 增加任务详情日志（含底层命令摘要、错误码、时间戳）。
- [x] 3.3 验证单任务失败隔离与 1GB 场景 UI 响应性，避免界面冻结。

## 4. Entry Points and Integration
- [x] 4.1 菜单栏入口实现：快速压缩、快速解压、最近任务、打开主窗口。
- [x] 4.2 Finder 右键项实现：压缩为 ZIP、压缩为 7z、解压到当前目录、解压到指定目录。
- [x] 4.3 完成 Finder Extension 到主程序的 App Group + XPC 通信与任务追踪联通。

## 5. Windows Compatibility and Settings
- [x] 5.1 实现 Windows 兼容净化（默认开启，排除 `__MACOSX/`、`.DS_Store`、`._*`）。
- [x] 5.2 实现设置页：默认格式、分卷大小、输出目录、兼容净化开关。
- [x] 5.3 校验关闭净化开关时行为可控且有明确风险提示。

## 6. Verification and Release Readiness
- [x] 6.1 补齐核心验收用例自动化/半自动化脚本（PRD 第 12 节 7 条用例）。
- [x] 6.2 增加跨平台兼容回归：Windows 10/11（资源管理器、7-Zip）解压验证。
- [x] 6.3 统计成功率、分卷成功率、崩溃率、首压耗时等 KPI 指标采集口径。
- [x] 6.4 完成变更验收：`openspec validate add-v1-macos-archive-capabilities --strict`。

## Dependency Notes
- 2.x 依赖 1.x。
- 3.x 可与 4.x 并行推进，但 4.3 依赖 3.1 的任务追踪能力。
- 5.x 依赖 2.x，且 5.2 依赖 3.1 的设置入口。
- 6.x 在 2~5 完成后执行。

## Completion Notes
- 6.2 已通过 `scripts/windows/regression.ps1` + `.github/workflows/windows-compat-regression.yml` 提供 Win10/Win11 家族（windows-2019/windows-2022）回归流程。
