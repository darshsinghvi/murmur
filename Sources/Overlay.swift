import Cocoa
import SwiftUI

final class OverlayState: ObservableObject {
    enum Phase { case hidden, listening, handsFree, command, working, message(String) }
    @Published var phase: Phase = .hidden
    @Published var levels: [Float] = Array(repeating: 0, count: 14)

    func push(_ level: Float) {
        levels.removeFirst()
        levels.append(level)
    }
}

struct OverlayView: View {
    @ObservedObject var state: OverlayState

    var body: some View {
        HStack(spacing: 8) {
            switch state.phase {
            case .working:
                ProgressView().controlSize(.small).tint(.white)
                Text("Writing").foregroundStyle(.white.opacity(0.8))
            case .message(let m):
                Text(m).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            default:
                Circle().fill(dotColor).frame(width: 7, height: 7)
                HStack(spacing: 2.5) {
                    ForEach(state.levels.indices, id: \.self) { i in
                        Capsule().fill(.white.opacity(0.9))
                            .frame(width: 3, height: 4 + CGFloat(state.levels[i]) * 18)
                    }
                }
                .animation(.linear(duration: 0.08), value: state.levels)
                if let label { Text(label).foregroundStyle(.white.opacity(0.7)) }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var dotColor: Color {
        if case .command = state.phase { return .orange }
        return .red
    }
    private var label: String? {
        switch state.phase {
        case .handsFree: return "Hands-free"
        case .command: return "Command"
        default: return nil
        }
    }
}

final class Overlay {
    let state = OverlayState()
    private let panel: NSPanel

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayView(state: state))
    }

    func show(_ phase: OverlayState.Phase) {
        state.phase = phase
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 180, y: f.minY + 24))
        }
        panel.orderFrontRegardless()
    }

    func flash(_ message: String) {
        show(.message(message))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if case .message = self?.state.phase { self?.hide() }
        }
    }

    func hide() {
        state.phase = .hidden
        state.levels = Array(repeating: 0, count: state.levels.count)
        panel.orderOut(nil)
    }
}
