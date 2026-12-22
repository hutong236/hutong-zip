## ADDED Requirements

### Requirement: Background Finder execution
系统 SHALL 对 Finder 快速操作直接执行并保持原有窗口状态和焦点。
#### Scenario: Cold launch
- **WHEN** 应用退出后用户右键压缩 ZIP 或 7z，或解压到当前位置
- **THEN** 无需再次确认，主窗口全程不闪现，仅显示独立进度窗
#### Scenario: Warm launch
- **WHEN** 主窗口已关闭、隐藏、最小化或正在编辑时收到请求
- **THEN** 保持原窗口状态与草稿，用户主动打开主窗口时可查看同一任务
#### Scenario: Multiple selections
- **WHEN** 同目录多选压缩或多选解压
- **THEN** 压缩合为一包，解压逐包处理并分别报告结果，重名默认追加序号保护已有输出

### Requirement: Finder service management
设置 SHALL 区分未安装、已安装、需更新及部分缺失，提供安装、修复、移除和系统启用指引。
#### Scenario: Repair services
- **WHEN** 三项服务之一缺失或指向旧路径并执行修复
- **THEN** 重新检查三项文件和可执行路径，不产生重复项，不修改无关服务，不将文件存在视为系统已启用

### Requirement: Compact desktop controls
系统 SHALL 将安装管理移出任务表单并按操作展示参数。
#### Scenario: Common compression
- **WHEN** 拖入普通文件
- **THEN** 显示默认输出路径和包名，允许直接压缩或展开高级选项
#### Scenario: Menu shortcut
- **WHEN** 通过菜单栏快速操作选好文件
- **THEN** 直接执行并复用进度窗，最近任务可定位到对应详情

### Requirement: Batch archive tools
系统 SHALL 支持合并压缩、分别压缩、逐包解压和独立同名目录，并在可读取大小时校验解压可用空间。
#### Scenario: Independent outputs
- **WHEN** 用户选择多个文件并启用分别压缩
- **THEN** 每个输入生成独立任务，已存在的同名输出得到保留

### Requirement: Presets and inspection
系统 SHALL 支持保存不含密码的命名预设，单包清单预览和完整性检查。
#### Scenario: Inspect without extracting
- **WHEN** 用户选中单个压缩包并请求预览或校验
- **THEN** 系统返回清单、校验结果或错误信息，不写入解压文件
