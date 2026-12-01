import AppKit
import AVFoundation
import os
import DictationCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DictationController!
    private var menu: StatusMenu!

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = DictationController()
        menu = StatusMenu(controller: controller)
        controller.menu = menu
        controller.start()
        if controller.needsSetup { controller.showSetup() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.servers.stopForQuit()
    }
}

enum Log {
    private static let logger = Logger(subsystem: "com.dictation.app", category: "dictation")
    private static let queue = DispatchQueue(label: "com.dictation.app.log")
    static let fileURL = Paths.logsDir.appendingPathComponent("dictation.log")

    /// Timings, settings and failure reasons only. Transcripts, cleaned
    /// text and the text before the cursor never go to the log.
    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: Paths.logsDir, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        }
    }
}
