import Foundation
import Testing
@testable import HutongZipCore

struct ArchiveCommandBuilderTests {
    @Test func buildCompressZipWithSanitizeAndSplit() throws {
        let request = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/a.txt", "/tmp/b"],
            outputPath: "/tmp/out",
            archiveName: "bundle",
            splitSizeMB: 100,
            password: nil,
            conflictPolicy: nil,
            sanitizeForWindows: true
        )

        let command = try ArchiveCommandBuilder.build(for: request)

        #expect(command.arguments.contains("a"))
        #expect(command.arguments.contains("-tzip"))
        #expect(command.arguments.contains("-v100m"))
        #expect(command.arguments.contains("-xr!__MACOSX"))
        #expect(command.arguments.contains("-xr!.DS_Store"))
        #expect(command.arguments.contains("-xr!._*"))
        #expect(command.arguments.contains("/tmp/out/bundle.zip"))
    }

    @Test func buildExtractUsesConflictPolicyAndOutput() throws {
        let request = ArchiveTaskRequest(
            operation: .extract,
            inputPaths: ["/tmp/a.7z"],
            outputPath: "/tmp/out",
            conflictPolicy: .rename
        )

        let command = try ArchiveCommandBuilder.build(for: request)

        #expect(command.arguments.first == "x")
        #expect(command.arguments.contains("-aou"))
        #expect(command.arguments.contains("-o/tmp/out"))
    }

    @Test func compressWithoutFormatThrows() {
        let request = ArchiveTaskRequest(
            operation: .compress,
            format: nil,
            inputPaths: ["/tmp/a"],
            outputPath: "/tmp"
        )

        #expect(throws: ArchiveError.self) {
            _ = try ArchiveCommandBuilder.build(for: request)
        }
    }

    @Test func customSplitLessThanOneIsRejectedByNormalization() {
        let request = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/a"],
            outputPath: "/tmp",
            splitSizeMB: 0
        )

        #expect(request.normalizedSplitSizeMB == nil)
        #expect(throws: ArchiveError.self) {
            _ = try ArchiveCommandBuilder.build(for: request)
        }
    }
}
