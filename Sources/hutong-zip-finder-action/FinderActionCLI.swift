import Foundation
import HutongZipCore

@main
struct HutongZipFinderActionCLI {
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
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            return
        }

        let client = try FinderXPCClient()

        switch command {
        case "compress-zip":
            let paths = Array(args.dropFirst())
            guard !paths.isEmpty else {
                throw ArchiveError(code: .engineFailure, message: "compress-zip 需要至少一个输入路径。")
            }
            let taskID = try await client.submit(
                FinderXPCSubmission(action: .compressToZip, selectedPaths: paths)
            )
            print("submitted: \(taskID.uuidString)")

        case "compress-7z":
            let paths = Array(args.dropFirst())
            guard !paths.isEmpty else {
                throw ArchiveError(code: .engineFailure, message: "compress-7z 需要至少一个输入路径。")
            }
            let taskID = try await client.submit(
                FinderXPCSubmission(action: .compressTo7z, selectedPaths: paths)
            )
            print("submitted: \(taskID.uuidString)")

        case "extract-here":
            guard args.count >= 2 else {
                throw ArchiveError(code: .engineFailure, message: "extract-here 需要压缩包路径。")
            }
            let archive = args[1]
            let destination = URL(fileURLWithPath: archive).deletingLastPathComponent().path
            let taskID = try await client.submit(
                FinderXPCSubmission(
                    action: .extractHere,
                    selectedPaths: [archive],
                    destinationPath: destination
                )
            )
            print("submitted: \(taskID.uuidString)")

        case "extract-to":
            guard args.count >= 3 else {
                throw ArchiveError(code: .engineFailure, message: "extract-to 需要压缩包路径和目标目录。")
            }
            let archive = args[1]
            let destination = args[2]
            let taskID = try await client.submit(
                FinderXPCSubmission(
                    action: .extractTo,
                    selectedPaths: [archive],
                    destinationPath: destination
                )
            )
            print("submitted: \(taskID.uuidString)")

        case "recent":
            let limit = args.count >= 2 ? Int(args[1]) ?? 20 : 20
            let tasks = try await client.recentTasks(limit: max(limit, 1))
            for task in tasks {
                let errorSuffix = task.error.map { " [\($0.code.rawValue)] \($0.message)" } ?? ""
                print("\(task.id.uuidString) \(task.operation.rawValue) \(task.state.rawValue) \(Int(task.progress * 100))%\(errorSuffix)")
            }

        default:
            printUsage()
        }
    }

    private static func printUsage() {
        print("""
        hutong-zip-finder-action commands:
          compress-zip <path...>
          compress-7z <path...>
          extract-here <archive>
          extract-to <archive> <destination>
          recent [limit]

        Notes:
          - This tool is intended to be called by Finder extension menu items.
          - The desktop app must be running to publish the shared XPC endpoint.
        """)
    }
}
