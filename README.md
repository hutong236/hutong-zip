# hutong-zip

一个面向 `macOS 12+` 的压缩工具，基于 Swift + SwiftUI + 7-Zip（`7zz/7z`）实现，支持：

- `ZIP` / `7z` 压缩与解压
- 分卷压缩与分卷自动识别解压
- 密码压缩与密码解压
- Windows 兼容净化（默认排除 `__MACOSX/`、`.DS_Store`、`._*`）
- 桌面端主窗口（SwiftUI）
- Finder 右键动作桥接（XPC + App Group）

## 技术栈

- Swift Package Manager（`swift-tools-version: 6.2`）
- SwiftUI（桌面端）
- SQLite（任务与日志存储）
- 7-Zip CLI（`7zz` / `7z`）

## 环境要求

- macOS 12+
- Xcode 16+（或等效 Swift 6.2 工具链）
- 已安装 7-Zip CLI：`7zz` 或 `7z`

安装 7-Zip（Homebrew）：

```bash
brew install p7zip
```

可通过环境变量指定引擎路径：

```bash
export HUTONG_ZIP_ENGINE=/opt/homebrew/bin/7zz
```

## 快速开始

### 1) 构建

```bash
swift build
```

### 2) 测试

```bash
swift test
```

### 3) 运行 CLI

```bash
swift run hutong-zip
```

### 4) 运行桌面端

```bash
swift run hutong-zip-app
```

## CLI 用法

帮助：

```bash
swift run hutong-zip
```

常用命令：

```bash
# 压缩
swift run hutong-zip compress --format zip --output /tmp/out /path/to/input
swift run hutong-zip compress --format 7z --output /tmp/out --name backup --split 500 /path/to/input
swift run hutong-zip compress --format 7z --output /tmp/out --password 123456 /path/to/input

# 解压
swift run hutong-zip extract --output /tmp/out /tmp/out/backup.7z
swift run hutong-zip extract --output /tmp/out --policy overwrite --password 123456 /tmp/out/secure.7z

# 任务管理
swift run hutong-zip list --limit 20
swift run hutong-zip logs <task-id>
swift run hutong-zip metrics
swift run hutong-zip cancel <task-id>
swift run hutong-zip retry <task-id>

# 设置
swift run hutong-zip settings show
swift run hutong-zip settings set-format zip
swift run hutong-zip settings set-split 100
swift run hutong-zip settings set-split off
swift run hutong-zip settings set-output /tmp/out
swift run hutong-zip settings sanitize on
```

## 桌面端与 Finder 集成（开发态）

默认 App Group 目录：

- `~/Library/Group Containers/group.com.hutong.zip`

开发调试可覆盖：

```bash
env HUTONG_ZIP_APP_GROUP_PATH=/tmp/hutong-zip-group \
    HUTONG_ZIP_XPC_SERVICE=com.hutong.zip.dev \
    .build/debug/hutong-zip-app
```

触发 Finder 动作 CLI（需要 app 端已启动并监听 XPC）：

```bash
.build/debug/hutong-zip-finder-action compress-zip /path/to/file
```

更多说明见：

- [docs/finder-integration.md](docs/finder-integration.md)

## 打包与回归

打包 macOS `.app`：

```bash
bash scripts/package_app.sh
```

输出：

- `dist/HutongZip.app`
- `dist/HutongZip.app.tgz`

验收冒烟脚本：

```bash
bash scripts/acceptance_smoke.sh
```

Windows 兼容回归：

- CI 工作流：`.github/workflows/windows-compat-regression.yml`
- 文档：`docs/windows-regression.md`
- 本地 PowerShell 脚本：`scripts/windows/regression.ps1`

## 目录结构

```text
Sources/
  HutongZipCore/              # 核心域模型、任务编排、引擎调用
  hutong-zip/                 # CLI 入口
  hutong-zip-app/             # SwiftUI 桌面端入口
  hutong-zip-finder-action/   # Finder 动作入口
Tests/
  HutongZipCoreTests/
docs/
scripts/
.github/workflows/
```

## 贡献建议

- 提交前至少执行：`swift test`
- 涉及跨平台兼容变更时，补充 `docs/windows-regression.md` 对应说明
- 新能力请同步更新 README 与脚本文档，保持命令可复制执行
