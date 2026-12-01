import AppKit

/// Pastes text at the cursor with ⌘V, then puts the old clipboard back.
enum Paster {
    /// Asks clipboard managers not to keep the dictated text.
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func paste(_ text: String, restoreAfter seconds: Double) {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { copy[type] = data }
            }
            return copy
        }
        pb.clearContents()
        pb.declareTypes([.string, transient], owner: nil)
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: transient)
        let changeCount = pb.changeCount

        pressCommandV()

        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            // If something else has used the clipboard since, leave it alone.
            guard pb.changeCount == changeCount else { return }
            pb.clearContents()
            let items = saved.filter { !$0.isEmpty }.map { copy -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in copy { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
