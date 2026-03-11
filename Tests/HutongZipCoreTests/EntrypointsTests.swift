import Testing
@testable import HutongZipCore

struct EntrypointsTests {
    @Test func buildMenuQuickCompressZipRequest() throws {
        let settings = AppSettings(defaultOutputPath: "/tmp")
        let req = try EntrypointRequestFactory.requestForMenuAction(
            action: .quickCompressZip,
            selectedPaths: ["/tmp/a"],
            outputPath: "/tmp/out",
            settings: settings
        )
        #expect(req.operation == .compress)
        #expect(req.format == .zip)
        #expect(req.outputPath == "/tmp/out")
    }

    @Test func buildFinderExtractHereRequest() throws {
        let settings = AppSettings(defaultOutputPath: "/tmp")
        let req = try EntrypointRequestFactory.requestForFinderInvocation(
            FinderInvocation(action: .extractHere, selectedPaths: ["/tmp/a.7z"], destinationPath: "/tmp/dst"),
            settings: settings
        )
        #expect(req.operation == .extract)
        #expect(req.inputPaths == ["/tmp/a.7z"])
        #expect(req.outputPath == "/tmp/dst")
    }
}
