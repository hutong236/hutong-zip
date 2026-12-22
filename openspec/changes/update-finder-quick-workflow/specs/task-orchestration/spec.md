## ADDED Requirements

### Requirement: Execution ownership
系统 SHALL 保证每次 Finder 请求只提交一次并由执行方确认取消。
#### Scenario: Delayed acknowledgement
- **WHEN** 同一请求因确认超时重复送达
- **THEN** 复用原任务标识，不重复写入输出
#### Scenario: Cancel a running archive
- **WHEN** 在进度窗取消运行中的任务
- **THEN** 执行进程停止后才标记已取消，清理本次未完成产物并保留原文件和既有输出

### Requirement: Actionable task history
任务列表 SHALL 提供全部、进行中、已完成、异常筛选，进行中置顶，其余按更新时间倒序，已取消可在全部中查找。
#### Scenario: Review results
- **WHEN** 查看已完成任务
- **THEN** 显示文件名、中文操作和状态、完成时间及结果定位入口，隐藏满进度条，详情含路径、ID 和日志
#### Scenario: Failed and active tasks
- **WHEN** 多项任务同时执行且其中一项失败
- **THEN** 共用一个进度窗，失败项可查看原因并重试，其他任务继续，关闭浮窗不取消任务
#### Scenario: Clear history
- **WHEN** 用户清除已完成记录
- **THEN** 仅移除成功记录，保留所有输出、运行中、排队和异常记录
