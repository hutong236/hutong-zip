# hutong-zip

一个面向 `macOS 12+` 的压缩工具，基于 Swift + SwiftUI + 7-Zip（`7zz/7z`）实现，支持：

- `ZIP` / `7z` 压缩与解压
- 分卷压缩与分卷自动识别解压
- 密码压缩与密码解压
- Windows 兼容净化（默认排除 `__MACOSX/`、`.DS_Store`、`._*`）
- 桌面端主窗口（SwiftUI）
- Finder 快速操作（后台启动、共享请求目录与独立进度窗）

## 1.4.0 使用说明

首次升级请先退出旧版，将新版放到固定位置后打开「设置 → Finder 快速操作 → 安装或修复」。旧版服务仍会直接运行 CLI。移动应用后也要修复服务路径。安装状态仅代表服务文件有效，系统启用状态请在 Finder 中确认。

- V1.1 快速操作直接执行，进度窗可收起，成功后约两秒关闭。任务暂停仅在引擎运行期间生效。退出进程后无法断点续传。
- V1.2 主窗口拖入文件后根据扩展名建议操作。高级参数可以折叠。历史显示最近 1000 条，支持搜索、筛选、查看日志与定位结果。清除成功记录不删除产物。
- V1.3 多选文件默认合并压缩，可选分别压缩。多选压缩包逐包解压，可选择同名文件夹。默认重名改名，手动选择覆盖时会写入已有文件。可读取解压大小时先检查磁盘容量。
- V1.4 在高级选项保存命名预设。预设不含密码。解压模式选择单个压缩包即可预览文件清单或检测完整性。大型清单截取前约 512 KB 和末尾摘要。

默认最多同时执行两个桌面任务。预估剩余时间仅在引擎报告进度后显示。成功记录默认永久保存，可在设置中改为 7、30 或 90 天。新任务不持久化明文密码，既有数据库记录不做历史改写。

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

- `dist/1.4.0/HutongZip.app`
- `dist/1.4.0/HutongZip.app.tgz`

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

### GitHub Actions 自动打包

推送到 master、提交 PR、推送与 VERSION 一致的 v 开头版本标签或手动运行 [macOS build and package](https://github.com/hutong236/hutong-zip/actions/workflows/ci.yml) 后，流水线运行 Swift 测试、构建 Release 应用并对解包后的程序执行签名验证和冒烟测试。成功后在该次运行的 Artifacts 下载应用压缩包及 SHA-256 校验文件，保留 30 天。版本号由 VERSION 文件管理。产物使用本地临时签名，未进行 Apple 公证。

### 自动发布

master 或匹配版本的标签构建成功后，流水线把本次构建的应用包和 SHA-256 文件发布到 [Releases](https://github.com/hutong236/hutong-zip/releases)，并重新下载逐字节核验。手动运行请选择 master。PR 仅执行构建验证。首次发布使用 v版本号，同一版本的新提交使用独立的构建后缀，保留原版本标签。
