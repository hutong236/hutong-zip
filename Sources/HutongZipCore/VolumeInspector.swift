import Foundation

public enum VolumeInspector {
    public static func missingVolumes(for selectedPath: String) -> [String] {
        let url = URL(fileURLWithPath: selectedPath)
        let directory = url.deletingLastPathComponent()
        let filename = url.lastPathComponent

        if let info = parseDotNumberPattern(filename) {
            let allNames = listDirectoryNames(directory)
            if allNames.isEmpty {
                return []
            }

            let existingIndexes = allNames.compactMap { name -> Int? in
                guard name.hasPrefix(info.prefix + ".") else { return nil }
                let suffix = String(name.dropFirst(info.prefix.count + 1))
                guard suffix.count == info.width, let value = Int(suffix) else { return nil }
                return value
            }

            guard let minIndex = existingIndexes.min(), let maxIndex = existingIndexes.max() else {
                return []
            }

            var missing: [String] = []
            for idx in minIndex...maxIndex where !existingIndexes.contains(idx) {
                let seq = String(format: "%0\(info.width)d", idx)
                missing.append(info.prefix + "." + seq)
            }
            return missing
        }

        if let info = parseZipSplitPattern(filename) {
            let allNames = listDirectoryNames(directory)
            if allNames.isEmpty {
                return []
            }

            let existingSplitIndexes = allNames.compactMap { name -> Int? in
                guard name.hasPrefix(info.base + ".z") else { return nil }
                let suffix = String(name.dropFirst((info.base + ".z").count))
                guard suffix.count == 2, let value = Int(suffix) else { return nil }
                return value
            }

            var missing: [String] = []
            if let maxSplit = existingSplitIndexes.max() {
                for idx in 1...maxSplit where !existingSplitIndexes.contains(idx) {
                    missing.append(info.base + ".z" + String(format: "%02d", idx))
                }
            }

            if !allNames.contains(info.base + ".zip") {
                missing.append(info.base + ".zip")
            }
            return missing
        }

        return []
    }

    private static func parseDotNumberPattern(_ filename: String) -> (prefix: String, width: Int)? {
        let pattern = "^(.*)\\.(\\d{3,})$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = regex.firstMatch(in: filename, range: range),
              let prefixRange = Range(match.range(at: 1), in: filename),
              let numRange = Range(match.range(at: 2), in: filename) else {
            return nil
        }
        let prefix = String(filename[prefixRange])
        let num = String(filename[numRange])
        return (prefix, num.count)
    }

    private static func parseZipSplitPattern(_ filename: String) -> (base: String, index: Int?)? {
        if filename.hasSuffix(".zip") {
            let base = String(filename.dropLast(4))
            return (base, nil)
        }

        let pattern = "^(.*)\\.z(\\d{2})$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = regex.firstMatch(in: filename, range: range),
              let baseRange = Range(match.range(at: 1), in: filename),
              let indexRange = Range(match.range(at: 2), in: filename),
              let index = Int(filename[indexRange]) else {
            return nil
        }

        return (String(filename[baseRange]), index)
    }

    private static func listDirectoryNames(_ directory: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        return files.map { $0.lastPathComponent }
    }
}
