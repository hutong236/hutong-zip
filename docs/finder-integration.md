# Finder 快速操作（1.4.0）

安装器为当前用户生成三个 Automator 服务。服务以参数数组传入路径，调用包内 hutong-zip-finder-action dispatch。ZIP 和 7z 合并所选项目，解压按每个压缩包生成请求。输出目录取第一个输入项的父目录。

助手将每个 UUID 对应的 JSON 原子写入 AppGroupPaths 下的 FinderInbox。应用未运行时以 --finder 和非激活配置启动。桌面调度器轮询并按 UUID 去重。助手最多轮询任务记录约 15 秒，未收到确认时提示用户检查任务列表，不重复调用引擎。超过 60 秒的请求会被拒绝。

设置里的检查会比较服务标识、脚本、参数传递方式和助手路径。安装或修复仅替换本应用的服务。移除不会删除任务历史。

## 旧版 XPC 开发接口

以下接口保留供已有集成使用。新版右键服务不依赖命名 XPC 服务。

This repository now includes a Finder action executable and XPC bridge contract used by the desktop app.

## Components

- `hutong-zip-app`
  - Starts the shared `TaskOrchestrator`.
  - Hosts a named XPC service (default `com.hutong.zip.xpc`).
- `hutong-zip-finder-action`
  - Implements the four Finder context actions:
    - `compress-zip`
    - `compress-7z`
    - `extract-here`
    - `extract-to`
  - Connects to the named XPC service and submits tasks via XPC.

## Shared App Group Paths

By default: `~/Library/Group Containers/group.com.hutong.zip`

Override for development/testing:

```bash
env HUTONG_ZIP_APP_GROUP_PATH=/tmp/hutong-zip-group HUTONG_ZIP_XPC_SERVICE=com.hutong.zip.dev .build/debug/hutong-zip-app
```

The following shared files are used:

- `tasks.sqlite`
- `settings.json`

## Manual Verification

1. Start desktop app target (`hutong-zip-app`).
2. Invoke finder action executable, e.g.:

```bash
.build/debug/hutong-zip-finder-action compress-zip /path/to/file
```

3. Confirm task appears in app task list and in shared DB-backed recent task list.
