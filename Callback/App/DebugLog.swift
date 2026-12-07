import CoreTransferable
import Foundation
import OSLog
import UniformTypeIdentifiers

/// A rolling debug log for troubleshooting calls, pairing and push.
///
/// Lines go to Apple's unified log (subsystem = bundle id, category =
/// "Callback": visible in Xcode and Console.app) and to a small file, so lines
/// written while the app ran in the background (woken by a call) are kept.
/// Never log tokens or passwords here: users share this file.
final class DebugLog: DebugLogging, @unchecked Sendable {
    /// The app's log. Resolve `DebugLogging` from the container instead where
    /// you can; the audio engine still logs here directly.
    static let shared = DebugLog()

    private let lock = NSLock()
    private var lines: [String] = []
    private let maxLines = 3000
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Callback", category: "Callback")
    private let fileURL: URL?
    private var unsavedLines = 0

    private static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        fileURL = dir?.appending(path: "callback-debug.log")
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        if let fileURL, let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            lines = text.split(separator: "\n").suffix(maxLines).map(String.init)
        }
    }

    func log(_ category: String, _ message: String) {
        let line = "\(Self.timestamp.string(from: Date())) [\(category)] \(message)"
        logger.log("[\(category, privacy: .public)] \(message, privacy: .public)")
        lock.withLock {
            lines.append(line)
            if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
            unsavedLines += 1
        }
        save()
    }

    private func save() {
        guard let fileURL else { return }
        let text: String = lock.withLock {
            unsavedLines = 0
            return lines.joined(separator: "\n") + "\n"
        }
        // Small file (a few hundred KB at most); write it whole, off the caller's thread.
        DispatchQueue.global(qos: .utility).async {
            try? text.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    var entries: [String] { lock.withLock { lines } }

    func clear() {
        lock.withLock { lines = [] }
        save()
    }

    func export(header: [String: String]) -> String {
        let info = Bundle.main.infoDictionary
        var head = [
            "Callback debug log",
            "App: \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))",
            "Exported: \(Self.timestamp.string(from: Date()))",
        ]
        head += header.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        return (head + ["", ""] + entries).joined(separator: "\n")
    }
}

/// Shares the log as a text file; the text is built when the user shares.
struct DebugLogFile: Transferable {
    let log: DebugLogging
    let header: [String: String]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            let url = FileManager.default.temporaryDirectory.appending(path: "Callback debug log.txt")
            try file.log.export(header: file.header).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
