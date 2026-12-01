import AppKit
import SwiftUI

/// What the floating pill says when it flashes before it fades.
enum OverlayFlash: String {
    case done, raw, failed, empty, stopped, starting

    var label: String {
        switch self {
        case .done: return "Done"
        case .raw: return "Raw text"
        case .failed: return "Failed"
        case .empty: return "No speech"
        case .stopped: return "Servers stopped"
        case .starting: return "Still starting"
        }
    }

    var color: Color {
        switch self {
        case .done: return Color(red: 0.3, green: 0.85, blue: 0.4)
        case .raw, .starting: return Color(red: 1, green: 0.75, blue: 0.2)
        case .failed: return Color(red: 1, green: 0.27, blue: 0.23)
        case .empty, .stopped: return Color(white: 0.7)
        }
    }

    var seconds: Double { (self == .failed || self == .stopped || self == .starting) ? 2 : 0.8 }
}

@MainActor
final class OverlayModel: ObservableObject {
    enum Phase: Equatable { case recording, working, flash(OverlayFlash) }
    static let barCount = 7
    @Published var phase: Phase = .recording
    @Published var bars: [Float] = Array(repeating: 0, count: barCount)
    @Published var seconds = 0
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    private var dot: Color {
        switch model.phase {
        case .recording: return Color(red: 1, green: 0.27, blue: 0.23)
        case .working: return Color(red: 1, green: 0.75, blue: 0.2)
        case .flash(let f): return f.color
        }
    }

    private var label: String {
        switch model.phase {
        case .recording: return String(format: "%d:%02d", model.seconds / 60, model.seconds % 60)
        case .working: return "Working"
        case .flash(let f): return f.label
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dot).frame(width: 12, height: 12)
            if model.phase == .recording {
                HStack(spacing: 3) {
                    ForEach(0..<OverlayModel.barCount, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.9))
                            .frame(width: 4, height: max(4, CGFloat(model.bars[i]) * 28))
                    }
                }
                .frame(height: 28)
            }
            Text(label).monospacedDigit()
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Capsule().fill(Color(white: 0.08).opacity(0.82)))
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The floating pill: a borderless panel that never takes focus and lets
/// clicks through. Red dot, live level and timer while you hold the key;
/// "Working" while it transcribes; then a short flash.
@MainActor
final class OverlayController {
    var position = "bottom"
    var enabled = true

    private let model = OverlayModel()
    private var panel: NSPanel?
    private var ticker: Timer?
    private var hideTask: Task<Void, Never>?
    private var level: Float = 0
    private var startedAt = Date()
    private let size = NSSize(width: 240, height: 44)

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: OverlayView(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        p.contentView = host
        return p
    }

    private func show() {
        hideTask?.cancel()
        let p = panel ?? makePanel()
        panel = p
        p.setFrameOrigin(origin())
        p.orderFrontRegardless()
    }

    private func origin() -> NSPoint {
        if position == "mouse" {
            let m = NSEvent.mouseLocation
            let f = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame ?? .zero
            let x = min(max(m.x + 16 - (size.width - 184) / 2, f.minX), f.maxX - size.width)
            let y = min(max(m.y - 24 - size.height, f.minY), f.maxY - size.height)
            return NSPoint(x: x, y: y)
        }
        let f = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return NSPoint(x: f.midX - size.width / 2, y: f.minY + 72)
    }

    func recording() {
        guard enabled else { return }
        ticker?.invalidate()
        level = 0
        startedAt = Date()
        model.bars = Array(repeating: 0, count: OverlayModel.barCount)
        model.seconds = 0
        model.phase = .recording
        show()
        // Ten times a second: scroll the level history and update the timer.
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        model.bars.removeFirst()
        model.bars.append(level)
        level *= 0.6 // fall back towards silence if the microphone goes quiet
        model.seconds = Int(Date().timeIntervalSince(startedAt))
    }

    /// Keeps the loudest level heard since the last tick.
    func level(_ x: Float) { level = max(level, x) }

    func working() {
        guard enabled, panel?.isVisible == true else { return }
        ticker?.invalidate()
        model.phase = .working
    }

    /// Flashes a word, then fades. Shows the pill first if it's hidden.
    func flash(_ kind: OverlayFlash) {
        guard enabled else { return }
        ticker?.invalidate()
        model.phase = .flash(kind)
        show()
        let delay = UInt64(kind.seconds * 1_000_000_000)
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        ticker?.invalidate()
        ticker = nil
        hideTask?.cancel()
        panel?.orderOut(nil)
    }
}
