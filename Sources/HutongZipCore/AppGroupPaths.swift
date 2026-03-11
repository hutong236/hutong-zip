import Foundation

public enum AppGroupPaths {
    public static let defaultGroupIdentifier = "group.com.hutong.zip"
    public static let defaultXPCServiceName = "com.hutong.zip.xpc"

    public static func baseDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["HUTONG_ZIP_APP_GROUP_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent(defaultGroupIdentifier, isDirectory: true)
    }

    public static func ensureBaseDirectory() throws -> URL {
        let base = baseDirectory()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        return base
    }

    public static func databaseURL() throws -> URL {
        try ensureBaseDirectory().appendingPathComponent("tasks.sqlite", isDirectory: false)
    }

    public static func settingsURL() throws -> URL {
        try ensureBaseDirectory().appendingPathComponent("settings.json", isDirectory: false)
    }

    public static func xpcEndpointURL() throws -> URL {
        try ensureBaseDirectory().appendingPathComponent("finder-xpc.endpoint", isDirectory: false)
    }

    public static func xpcServiceName() -> String {
        if let override = ProcessInfo.processInfo.environment["HUTONG_ZIP_XPC_SERVICE"], !override.isEmpty {
            return override
        }
        return defaultXPCServiceName
    }
}
