import AppKit
import UniformTypeIdentifiers
import DictationCore

/// Choosing folders and files for voice memos, from the menu or Settings.
extension DictationController {
    private func openPanel(_ configure: (NSOpenPanel) -> Void) -> [URL] {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        configure(panel)
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// The folder to watch for recordings you save from the phone.
    func chooseMemoFolder() {
        let current = Paths.expand(config.memosFolder)
        let urls = openPanel { p in
            p.message = "Choose the folder you save voice memos to (for example one in iCloud Drive)."
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.canCreateDirectories = true
            p.directoryURL = FileManager.default.fileExists(atPath: current.path)
                ? current : current.deletingLastPathComponent()
        }
        guard let url = urls.first else { return }
        set("memos_folder", Paths.abbreviate(url))
        set("memos_source", MemoSource.folder.rawValue)
    }

    func chooseMemoOutputFolder() {
        let urls = openPanel { p in
            p.message = "Choose where to save memo transcripts."
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.canCreateDirectories = true
            p.directoryURL = Paths.expand(config.memosOutputDir)
        }
        if let url = urls.first { set("memos_output_dir", Paths.abbreviate(url)) }
    }

    /// One file every transcript is also added to, such as a running notes file.
    func chooseMemoAppendFile() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.message = "Each new transcript is added to the end of this file. An existing file is kept; nothing in it is replaced."
        panel.nameFieldStringValue = "Voice memos.md"
        panel.directoryURL = Paths.expand(config.memosOutputDir)
        panel.canCreateDirectories = true
        // If you pick a file that exists, the panel asks whether to replace
        // it; the app never does, it only adds to the end.
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set("memos_append_file", Paths.abbreviate(url))
    }

    func chooseFilesToTranscribe() {
        let urls = openPanel { p in
            p.message = "Choose recordings to transcribe. You can drag a memo out of the Voice Memos app into Finder first."
            p.canChooseFiles = true
            p.canChooseDirectories = false
            p.allowsMultipleSelection = true
            p.allowedContentTypes = [.audio, .movie]
        }
        if !urls.isEmpty { memos.transcribe(files: urls) }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func openMemoOutputFolder() {
        let dir = Paths.expand(config.memosOutputDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

extension StatusMenu {
    /// The Voice memos submenu.
    static func memosItem(_ c: DictationController) -> NSMenuItem {
        c.memos.scan() // so the status line is current
        let cfg = c.config
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(ActionItem(c.memos.statusText, enabled: false) {})
        m.addItem(ActionItem("Transcribe new memos", checked: cfg.memosEnabled) {
            c.set("memos_enabled", !cfg.memosEnabled)
        })
        if c.memos.status == .needsFullDiskAccess {
            m.addItem(ActionItem("Open Full Disk Access settings…") { c.openFullDiskAccessSettings() })
        }
        m.addItem(.separator())

        m.addItem(ActionItem(MemoSource.voiceMemos.title, checked: cfg.memosSource == .voiceMemos) {
            c.set("memos_source", MemoSource.voiceMemos.rawValue)
        })
        let folderName = Paths.expand(cfg.memosFolder).lastPathComponent
        m.addItem(ActionItem("\(MemoSource.folder.title): \(folderName)", checked: cfg.memosSource == .folder) {
            c.set("memos_source", MemoSource.folder.rawValue)
        })
        m.addItem(ActionItem("Choose folder…") { c.chooseMemoFolder() })
        m.addItem(.separator())

        let older = NSMenu()
        for (title, days) in [("From the last day", 1.0), ("From the last week", 7.0), ("From the last month", 31.0)] {
            older.addItem(ActionItem(title, enabled: cfg.memosEnabled) { c.memos.includeOlder(days: days) })
        }
        older.autoenablesItems = false
        let olderItem = NSMenuItem(title: "Transcribe older memos", action: nil, keyEquivalent: "")
        olderItem.submenu = older
        m.addItem(olderItem)
        m.addItem(ActionItem("Transcribe a file…") { c.chooseFilesToTranscribe() })
        m.addItem(.separator())

        let recent = c.memos.recent
        if let latest = recent.first {
            m.addItem(ActionItem("Paste “\(latest.title)” at the cursor") {
                guard let text = c.memos.text(of: latest) else { NSSound.beep(); return }
                // After the menu has closed and the app you were in has focus again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    Paster.paste(text, restoreAfter: c.config.restoreClipboardAfter)
                }
            })
            m.addItem(ActionItem("Copy a recent transcript:", enabled: false) {})
            let when = DateFormatter()
            when.dateStyle = .short
            when.timeStyle = .short
            for entry in recent {
                m.addItem(ActionItem("   \(entry.title), \(when.string(from: entry.at))") {
                    guard let text = c.memos.text(of: entry) else { NSSound.beep(); return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                })
            }
            m.addItem(.separator())
        }

        m.addItem(ActionItem("Open transcripts folder") { c.openMemoOutputFolder() })
        m.addItem(ActionItem("Save transcripts to…") { c.chooseMemoOutputFolder() })
        if let file = cfg.memosAppendFile {
            let name = Paths.expand(file).lastPathComponent
            m.addItem(ActionItem("Also adding each to \(name)", checked: true) { c.set("memos_append_file", nil) })
        } else {
            m.addItem(ActionItem("Also add each to one file…") { c.chooseMemoAppendFile() })
        }
        let local = cfg.cleanup.isLocal
        m.addItem(ActionItem("Clean up memos" + (local ? "" : " (off with Claude)"),
                             checked: cfg.memosCleanup && local, enabled: local) {
            c.set("memos_cleanup", !cfg.memosCleanup)
        })

        let item = NSMenuItem(title: "Voice memos", action: nil, keyEquivalent: "")
        item.submenu = m
        return item
    }
}
