import Foundation

enum Diagnostics {
    private static let isEnabled = ProcessInfo.processInfo.environment["LOCUS_DEBUG"] == "1"
    private static let queue = DispatchQueue(label: "com.sergey.locus.diagnostics")

    static func log(_ message: @autoclosure () -> String) {
        guard isEnabled else {
            return
        }

        let output = message()
        queue.async {
            print(output)
        }
    }

    static func permission(_ message: @autoclosure () -> String) {
        let output = message()
        queue.async {
            if isEnabled {
                print(output)
            }
            appendPermissionLog(output)
        }
    }

    private static func appendPermissionLog(_ message: String) {
        guard let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return
        }

        let logDirectory = libraryURL.appendingPathComponent("Logs/Locus", isDirectory: true)
        let logURL = logDirectory.appendingPathComponent("permission.log")
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)

        let line = "\(Date()) \(message)\n"
        guard let data = line.data(using: .utf8) else {
            return
        }

        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            _ = try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }
}
