import Foundation
import HutongZipCore

@main
struct HutongZipCLI {
    static func main() async {
        do {
            try await run()
        } catch let error as ArchiveError {
            fputs("error [\(error.code.rawValue)]: \(error.message)\n", stderr)
            exit(1)
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else {
            printUsage()
            return
        }

        let settingsStore = FileSettingsStore(fileURL: try AppGroupPaths.settingsURL())
        let settings = try settingsStore.load()

        let taskStore = try SQLiteTaskStore(databasePath: AppGroupPaths.databaseURL().path)
        let orchestrator = TaskOrchestrator(
            service: ProcessArchiveService(),
            taskStore: taskStore
        )

        switch command {
        case "compress":
            let request = try buildCompressRequest(arguments: Array(arguments.dropFirst()), defaults: settings)
            let taskID = try await orchestrator.submit(request: request)
            try await waitForCompletion(taskID: taskID, orchestrator: orchestrator)

        case "extract":
            let request = try buildExtractRequest(arguments: Array(arguments.dropFirst()), defaults: settings)
            let taskID = try await orchestrator.submit(request: request)
            try await waitForCompletion(taskID: taskID, orchestrator: orchestrator)

        case "cancel":
            guard arguments.count >= 2, let taskID = UUID(uuidString: arguments[1]) else {
                throw ArchiveError(code: .engineFailure, message: "cancel 需要 task-id 参数。")
            }
            try await orchestrator.cancel(taskID: taskID)
            print("canceled: \(taskID.uuidString)")

        case "retry":
            guard arguments.count >= 2, let taskID = UUID(uuidString: arguments[1]) else {
                throw ArchiveError(code: .engineFailure, message: "retry 需要 task-id 参数。")
            }
            let newID = try await orchestrator.retry(taskID: taskID)
            try await waitForCompletion(taskID: newID, orchestrator: orchestrator)

        case "list":
            let limit = parseIntFlag(name: "--limit", args: Array(arguments.dropFirst())) ?? 20
            let tasks = try await orchestrator.recentTasks(limit: limit)
            for task in tasks {
                let errorTag = task.error.map { " [\($0.code.rawValue)] \($0.message)" } ?? ""
                print("\(task.id.uuidString) \(task.operation.rawValue) \(task.state.rawValue) \(Int(task.progress * 100))%\(errorTag)")
            }

        case "logs":
            guard arguments.count >= 2, let taskID = UUID(uuidString: arguments[1]) else {
                throw ArchiveError(code: .engineFailure, message: "logs 需要 task-id 参数。")
            }
            let logs = try await orchestrator.taskLogs(taskID: taskID)
            let formatter = ISO8601DateFormatter()
            for log in logs {
                print("[\(formatter.string(from: log.timestamp))] \(log.message)")
            }

        case "metrics":
            let tasks = try await orchestrator.recentTasks(limit: 10_000)
            let snapshot = TaskMetricsCalculator.from(tasks: tasks)
            print("total=\(snapshot.total)")
            print("success=\(snapshot.success)")
            print("failed=\(snapshot.failed)")
            print("canceled=\(snapshot.canceled)")
            print("success_rate=\(String(format: "%.2f%%", snapshot.successRate * 100))")
            print("failure_rate=\(String(format: "%.2f%%", snapshot.failureRate * 100))")
            print("cancel_rate=\(String(format: "%.2f%%", snapshot.cancellationRate * 100))")
            if let median = snapshot.medianFirstCompletionSeconds {
                print("median_first_completion_seconds=\(String(format: "%.2f", median))")
            } else {
                print("median_first_completion_seconds=n/a")
            }

        case "settings":
            try handleSettings(arguments: Array(arguments.dropFirst()), settingsStore: settingsStore, current: settings)

        default:
            printUsage()
        }
    }

    private static func buildCompressRequest(arguments: [String], defaults: AppSettings) throws -> ArchiveTaskRequest {
        let formatRaw = parseStringFlag(name: "--format", args: arguments) ?? defaults.defaultFormat.rawValue
        guard let format = ArchiveFormat(rawValue: formatRaw) else {
            throw ArchiveError(code: .engineFailure, message: "--format 仅支持 zip 或 7z。")
        }

        let output = parseStringFlag(name: "--output", args: arguments) ?? defaults.defaultOutputPath
        let name = parseStringFlag(name: "--name", args: arguments)
        let split = parseIntFlag(name: "--split", args: arguments)
        let password = parseStringFlag(name: "--password", args: arguments)
        let sanitize = arguments.contains("--no-sanitize") ? false : defaults.sanitizeForWindows

        let inputs = positionalArguments(arguments)
        guard !inputs.isEmpty else {
            throw ArchiveError(code: .engineFailure, message: "compress 至少需要一个输入路径。")
        }

        return ArchiveTaskRequest(
            operation: .compress,
            format: format,
            inputPaths: inputs,
            outputPath: output,
            archiveName: name,
            splitSizeMB: split,
            password: password,
            conflictPolicy: nil,
            sanitizeForWindows: sanitize
        )
    }

    private static func buildExtractRequest(arguments: [String], defaults: AppSettings) throws -> ArchiveTaskRequest {
        let output = parseStringFlag(name: "--output", args: arguments) ?? defaults.defaultOutputPath
        let password = parseStringFlag(name: "--password", args: arguments)
        let policyRaw = parseStringFlag(name: "--policy", args: arguments) ?? ConflictPolicy.skip.rawValue

        guard let conflictPolicy = ConflictPolicy(rawValue: policyRaw) else {
            throw ArchiveError(code: .engineFailure, message: "--policy 仅支持 skip|overwrite|rename。")
        }

        let inputs = positionalArguments(arguments)
        guard inputs.count == 1 else {
            throw ArchiveError(code: .engineFailure, message: "extract 需要且仅需要一个压缩包路径。")
        }

        return ArchiveTaskRequest(
            operation: .extract,
            format: nil,
            inputPaths: [inputs[0]],
            outputPath: output,
            archiveName: nil,
            splitSizeMB: nil,
            password: password,
            conflictPolicy: conflictPolicy,
            sanitizeForWindows: defaults.sanitizeForWindows
        )
    }

    private static func waitForCompletion(taskID: UUID, orchestrator: TaskOrchestrator) async throws {
        print("task: \(taskID.uuidString)")
        while true {
            let task = try await orchestrator.recentTasks(limit: 200).first(where: { $0.id == taskID })
            guard let task else {
                try await Task.sleep(nanoseconds: 100_000_000)
                continue
            }

            print("progress: \(Int(task.progress * 100))% state=\(task.state.rawValue)")
            if task.state == .success {
                print("done")
                return
            }
            if task.state == .failed {
                throw task.error ?? ArchiveError(code: .engineFailure, message: "任务失败。")
            }
            if task.state == .canceled {
                throw ArchiveError(code: .engineFailure, message: "任务已取消。")
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private static func handleSettings(arguments: [String], settingsStore: FileSettingsStore, current: AppSettings) throws {
        guard let action = arguments.first else {
            print("format=\(current.defaultFormat.rawValue)")
            print("split=\(current.defaultSplitSizeMB.map(String.init) ?? "off")")
            print("output=\(current.defaultOutputPath)")
            print("sanitize=\(current.sanitizeForWindows ? "on" : "off")")
            return
        }

        var updated = current
        switch action {
        case "show":
            print("format=\(current.defaultFormat.rawValue)")
            print("split=\(current.defaultSplitSizeMB.map(String.init) ?? "off")")
            print("output=\(current.defaultOutputPath)")
            print("sanitize=\(current.sanitizeForWindows ? "on" : "off")")
            return

        case "set-format":
            guard arguments.count >= 2, let format = ArchiveFormat(rawValue: arguments[1]) else {
                throw ArchiveError(code: .engineFailure, message: "set-format 仅支持 zip|7z")
            }
            updated.defaultFormat = format

        case "set-split":
            guard arguments.count >= 2 else {
                throw ArchiveError(code: .engineFailure, message: "set-split 需要 >= 1 的整数，或 off 关闭默认分卷。")
            }
            if arguments[1] == "off" {
                updated.defaultSplitSizeMB = nil
                break
            }
            guard let split = Int(arguments[1]), split >= 1 else {
                throw ArchiveError(code: .engineFailure, message: "set-split 需要 >= 1 的整数，或 off 关闭默认分卷。")
            }
            updated.defaultSplitSizeMB = split

        case "set-output":
            guard arguments.count >= 2 else {
                throw ArchiveError(code: .engineFailure, message: "set-output 需要路径参数。")
            }
            updated.defaultOutputPath = arguments[1]

        case "sanitize":
            guard arguments.count >= 2 else {
                throw ArchiveError(code: .engineFailure, message: "sanitize 需要 on|off。")
            }
            switch arguments[1] {
            case "on":
                updated.sanitizeForWindows = true
            case "off":
                updated.sanitizeForWindows = false
                fputs("warning: 已关闭 Windows 兼容净化，Windows 解压可能出现 __MACOSX/.DS_Store/._* 元数据文件。\n", stderr)
            default:
                throw ArchiveError(code: .engineFailure, message: "sanitize 需要 on|off。")
            }

        default:
            throw ArchiveError(code: .engineFailure, message: "未知 settings 子命令。")
        }

        try settingsStore.save(updated)
        print("settings updated")
    }

    private static func parseStringFlag(name: String, args: [String]) -> String? {
        guard let index = args.firstIndex(of: name), args.count > index + 1 else {
            return nil
        }
        return args[index + 1]
    }

    private static func parseIntFlag(name: String, args: [String]) -> Int? {
        guard let value = parseStringFlag(name: name, args: args) else {
            return nil
        }
        return Int(value)
    }

    private static func positionalArguments(_ args: [String]) -> [String] {
        let flagsWithValues: Set<String> = [
            "--format",
            "--output",
            "--name",
            "--split",
            "--password",
            "--policy",
            "--limit"
        ]
        let flagsWithoutValues: Set<String> = [
            "--no-sanitize"
        ]

        var result: [String] = []
        var index = 0
        while index < args.count {
            let token = args[index]
            if flagsWithValues.contains(token) {
                index += 2
                continue
            }
            if flagsWithoutValues.contains(token) {
                index += 1
                continue
            }
            result.append(token)
            index += 1
        }
        return result
    }

    private static func printUsage() {
        print("""
        hutong-zip commands:
          compress --format zip|7z --output <dir> [--name <archive>] [--split <mb>] [--password <pwd>] [--no-sanitize] <input...>
          extract --output <dir> [--policy skip|overwrite|rename] [--password <pwd>] <archive>
          list [--limit <n>]
          logs <task-id>
          metrics
          cancel <task-id>
          retry <task-id>
          settings [show|set-format|set-split(<mb>|off)|set-output|sanitize]
        """)
    }
}
