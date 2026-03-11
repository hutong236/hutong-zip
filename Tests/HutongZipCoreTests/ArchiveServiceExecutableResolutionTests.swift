import Testing
@testable import HutongZipCore

struct ArchiveServiceExecutableResolutionTests {
    @Test func resolvesFromCommonHomebrewPathWhenGUIPathIsMissing() {
        let resolved = ProcessArchiveService.resolveExecutablePath(
            preferred: "7zz",
            fallback: "7zz",
            envPath: "/usr/bin:/bin",
            appBundleExecutableDirectory: nil,
            fileIsExecutable: { path in
                path == "/opt/homebrew/bin/7z"
            }
        )

        #expect(resolved == "/opt/homebrew/bin/7z")
    }

    @Test func prefersAbsolutePreferredExecutablePath() {
        let resolved = ProcessArchiveService.resolveExecutablePath(
            preferred: "/custom/bin/7zz",
            fallback: "7zz",
            envPath: "/usr/bin:/bin",
            appBundleExecutableDirectory: nil,
            fileIsExecutable: { path in
                path == "/custom/bin/7zz"
            }
        )

        #expect(resolved == "/custom/bin/7zz")
    }
}
