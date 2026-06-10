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
}
