// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// On-screen log. It is the only diagnostics channel: the user copies and sends it.
/// Can be written from any thread.
final class LogBus {
    static let shared = LogBus()

    private let lock = NSLock()
    private var buffer: [String] = []

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// 0.7.4: keys sent by the bike (service password, update password…)
    /// are not written to the log, so it can be shared. Only the log
    /// text changes: what is sent to and received from the bike stays the same.
    private static let secretPattern = try? NSRegularExpression(
        pattern: #"("(?:password|passwd|pwd|pass|btPin|pin|token|secret|secretKey|privateKey)"\s*:\s*")([^"]*)(")"#,
        options: [.caseInsensitive])

    static func redact(_ text: String) -> String {
        guard let re = secretPattern, text.contains("\"") else { return text }
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length),
                                           withTemplate: "$1•••$3")
    }

    func log(_ message: String) {
        let message = LogBus.redact(message)
        lock.lock()
        let line = formatter.string(from: Date()) + " " + message
        buffer.append(line)
        if buffer.count > 3000 {
            buffer.removeFirst(1000)
        }
        lock.unlock()
        NSLog("%@", line)
    }

    func clear() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
    }

    /// The last `count` lines.
    func recent(_ count: Int) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(buffer.suffix(count))
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return buffer.joined(separator: "\n")
    }
}

func logLine(_ message: String) {
    LogBus.shared.log(message)
}
