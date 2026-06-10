import Foundation

enum Diagnostics {
    private static let isEnabled = ProcessInfo.processInfo.environment["LOCUS_DEBUG"] == "1"

    static func log(_ message: @autoclosure () -> String) {
        guard isEnabled else {
            return
        }

        let output = message()
        DispatchQueue.global(qos: .utility).async {
            print(output)
        }
    }
}
