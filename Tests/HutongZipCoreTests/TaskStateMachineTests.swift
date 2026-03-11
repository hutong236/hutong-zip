import Testing
@testable import HutongZipCore

struct TaskStateMachineTests {
    @Test func validTransitions() {
        #expect(TaskState.pending.canTransition(to: .running))
        #expect(TaskState.running.canTransition(to: .success))
        #expect(TaskState.running.canTransition(to: .failed))
        #expect(TaskState.running.canTransition(to: .canceled))
    }

    @Test func invalidTransitions() {
        #expect(!TaskState.success.canTransition(to: .running))
        #expect(!TaskState.failed.canTransition(to: .running))
        #expect(!TaskState.canceled.canTransition(to: .success))
    }

    @Test func errorMapperMapsWrongPassword() {
        let req = ArchiveTaskRequest(operation: .extract, inputPaths: ["/tmp/a.7z"], outputPath: "/tmp")
        let err = ArchiveErrorMapper.map(exitCode: 2, stderr: "Wrong password", request: req)
        #expect(err.code == .wrongPassword)
    }

    @Test func errorMapperFallbacksToEngineFailure() {
        let req = ArchiveTaskRequest(operation: .extract, inputPaths: ["/tmp/a.7z"], outputPath: "/tmp")
        let err = ArchiveErrorMapper.map(exitCode: 1, stderr: "unknown", request: req)
        #expect(err.code == .engineFailure)
    }

    @Test func errorMapperMapsMissingEngineBinary() {
        let req = ArchiveTaskRequest(operation: .compress, format: .zip, inputPaths: ["/tmp/a"], outputPath: "/tmp")
        let err = ArchiveErrorMapper.map(
            exitCode: 127,
            stderr: "/usr/bin/env: 7zz: No such file or directory",
            request: req
        )
        #expect(err.code == .engineFailure)
        #expect(err.message.contains("未找到压缩引擎"))
    }
}
