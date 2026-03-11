import Foundation
import Testing
@testable import HutongZipCore

struct VolumeInspectorTests {
    @Test func detectsMissingDotNumberVolumes() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data().write(to: dir.appendingPathComponent("archive.7z.001"))
        try Data().write(to: dir.appendingPathComponent("archive.7z.003"))

        let missing = VolumeInspector.missingVolumes(for: dir.appendingPathComponent("archive.7z.001").path)
        #expect(missing == ["archive.7z.002"])
    }

    @Test func detectsMissingZipMainFile() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data().write(to: dir.appendingPathComponent("backup.z01"))
        try Data().write(to: dir.appendingPathComponent("backup.z02"))

        let missing = VolumeInspector.missingVolumes(for: dir.appendingPathComponent("backup.z01").path)
        #expect(missing == ["backup.zip"])
    }

    private func makeTempDirectory() throws -> URL {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = base.appendingPathComponent("hutong-zip-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
